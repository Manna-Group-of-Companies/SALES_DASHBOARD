/**
 * The single API client for the Sales module.
 *
 * Everything that talks to ERPNext lives here, in one file, the same way
 * `services/api.dart` does in the field-sales app — one `Api` object, one place
 * to look when an endpoint or a field name changes.
 *
 * Layout:
 *   1. Auth plumbing      — credentials, axios instance, CSRF, error unwrapping
 *   2. Frappe REST        — typed wrappers over /api/resource
 *   3. Api.auth           — sign in / out
 *   4. Api.catalog        — products, customers, credit check
 *   5. Api.notify         — the notification feed
 *   6. Api.stock          — minimum stock, reservations, replenishment
 *   7. Api.orders         — the order lifecycle
 *   8. Api.importer       — Excel import
 *   9. Api.hr             — employees, attendance, leave
 *
 * Every method works against either the real site or the in-memory fixture
 * backend, switched by `USE_MOCK`. The mock branch is not a stub: it is a
 * working implementation of the same behaviour, so the UI can be driven
 * end-to-end before the ERPNext doctypes exist.
 */

import axios, { AxiosError, type AxiosInstance, type AxiosRequestConfig } from 'axios';

import type {
  AppNotification,
  AttendanceLog,
  AttendanceRecord,
  AttendanceRegularization,
  FieldLeaveRequest,
  OrderDetail,
  OrderLine,
  LocationCheck,
  SalesCustomer,
  SalesLead,
  SalesRoute,
  SalesPerson,
  SalesVisit,
  TeamOrder,
  Trip,
  TripExpense,
  TripLeg,
  TripRates,
  AttendanceStatus,
  Customer,
  Department,
  Employee,
  EmploymentType,
  FulfilmentSource,
  LeaveRequest,
  LeaveStatus,
  LeaveType,
  CombinedOrder,
  ItemOption,
  LeadOrder,
  MinStockLine,
  ProductionOrderRow,
  Dispatch,
  DispatchableLine,
  DispatchLine,
  TripTrack,
  NotificationKind,
  NotificationSeverity,
  Order,
  OrderItem,
  OrderStatus,
  Product,
  ProductCategory,
  Role,
  TimelineEntry,
  User,
  WeeklyGroup,
} from '@/domain/types';
import { DEPARTMENTS, LEAVE_TYPE_LABEL } from '@/domain/types';
import { isWeeklyOff, shiftDays, workingDaysBetween } from '@/domain/hrRules';
import {
  canApprove,
  canEditItems,
  effectiveDeliveryDate,
  formatDate,
  isPostApprovalEdit,
  isRateLocked,
  weekEndOf,
  weekStartOf,
} from '@/domain/orderRules';
import { normaliseWeights, orderTotal } from '@/domain/productRules';
import {
  expenseOwner,
  parseTagged,
  tripTotalsFromLegs,
  withVehicle,
  LEG_MODES,
  RATE_FALLBACK,
  type VehicleChange,
} from '@/domain/trips';
import { allItemsReady, firstStage, isTerminalStage } from '@/domain/processStages';
import { round2 } from '@/domain/productRules';
import { unitRateFor, weightUnit } from '@/domain/solutionLine';
import { kindOf, packsText, rollCount } from '@/domain/accountantView';
import type { PlantLine, PlantOrder } from '@/domain/plantBoard';
import { orderApprovals, ownerName, type VersionEntry } from '@/domain/orderApprovals';
import { addDays, isoDate } from '@/domain/weeks';

import { frappeNow, frappeToday, noteServerDate, serverNow } from '@/domain/serverClock';
import {
  customerFromLead,
  gstin as leadGstin,
  held as heldByServer,
  heldMessage,
  salesOrderFromLeadOrder,
  unit as orderUnit,
} from '@/domain/leadConversion';
import { getOrderRoute } from './paymentCommitments';
import {
  approvalConditionProblem,
  COMMENT_EMPTY,
  commentAuthorRole,
  mayAddFollowUpNote,
  defaultConditionDue,
  GM_DOES_NOT_PUSH,
  orderActions,
  SALES_MANAGER_CANNOT_APPROVE,
} from '@/domain/creditCommitment';
import { stockFromKg, weightPerBelt, type StockFromKg } from '@/domain/stockFromKg';
import { asOnThePhone } from '@/domain/stockView';
import {
  COND_CLOSED,
  COND_OPEN,
  nextConditionStatus,
  type ConditionAction,
} from '@/domain/creditCondition';
import { checkCapture } from '@/domain/capture';
import { areaOf, hasFix } from '@/domain/geo';
import { DISPATCHED, rollUp } from '@/domain/production';
import { isFullyDispatched, remainingToDispatch } from '@/domain/dispatch';
import { planCombinedOrders, type CombinableOrder } from '@/domain/combinedOrders';

import {
  UNIT_TERRITORY_ROOT,
  VISIBILITY_FIELD,
  territorySubtree,
} from '@/domain/visibility';
import {
  PRODUCTION_STATUS,
  PO_STATUS,
  LEAD_ORDER_STATUS,
  escalationLockReason,
  isApproved,
  isSet as isLinkSet,
  leadOrderApproved,
  rateEditable,
  statusAllowsEdit,
} from '@/domain/orderStatus';

import { USE_MOCK } from './config';
import {
  ATTENDANCE_FIELD,
  CUSTOMER_FIELD,
  DOCTYPE,
  EMPLOYEE_FIELD,
  ITEM_FIELD,
  ITEM_CATEGORIES,
  ITEM_CATEGORY_TO_LINE,
  LINE_CATEGORY_TO_ITEM,
  DISPATCH_FIELD,
  DISPATCH_ITEM_FIELD,
  DISPATCH_STATUS,
  LEAD_ORDER_FIELD,
  LEAD_ORDER_ITEM_FIELD,
  COMBINED_ORDER_FIELD,
  COMBINED_ORDER_STATUS,
  ATTENDANCE_LOG_FIELD,
  LEAVE_FIELD,
  LEAD_FIELD,
  CUSTOMER_SITE_FIELD,
  SALES_CUSTOMER_FIELD,
  SALES_ROUTE_FIELD,
  SALES_ORDER_FIELD,
  SALES_ORDER_ITEM_FIELD,
  SALES_VISIT_FIELD,
  TRIP_EXPENSE_FIELD,
  TRIP_FIELD,
  TRIP_LEG_FIELD,
  TRIP_RATE_FIELD,
  LEAVE_REQUEST_FIELD,
  METHOD,
  REGULARIZATION_FIELD,
  SALES_PERSON_FIELD,
  OPTIONAL_EMPLOYEE_FIELD,
  USER_FIELD,
  BIN_FIELD,
  FG_WAREHOUSE,
} from './endpoints';
import { clone, delay, getDb, mutate, nextOrderNo, nowIso, uid } from './mock/db';
import { MOCK_CREDENTIALS } from './mock/fixtures';

// ===========================================================================
// 1. AUTH PLUMBING
// ===========================================================================

export interface Credentials {
  apiKey?: string;
  apiSecret?: string;
  csrfToken?: string;
}

const CREDENTIALS_KEY = 'manna.sales.auth';
const SESSION_KEY = 'manna.sales.session';

let credentials: Credentials = loadCredentials();

function loadCredentials(): Credentials {
  try {
    const raw = localStorage.getItem(CREDENTIALS_KEY);
    return raw ? (JSON.parse(raw) as Credentials) : {};
  } catch {
    return {};
  }
}

export function setCredentials(next: Credentials): void {
  credentials = { ...credentials, ...next };
  try {
    localStorage.setItem(CREDENTIALS_KEY, JSON.stringify(credentials));
  } catch {
    /* private mode — in-memory only */
  }
}

export function clearCredentials(): void {
  credentials = {};
  try {
    localStorage.removeItem(CREDENTIALS_KEY);
  } catch {
    /* ignore */
  }
}

export const http: AxiosInstance = axios.create({
  baseURL: '/',
  // Frappe's `sid` cookie is how non-token logins stay authenticated.
  withCredentials: true,
  headers: { Accept: 'application/json' },
});

http.interceptors.request.use((config) => {
  const { apiKey, apiSecret, csrfToken } = credentials;
  if (apiKey && apiSecret) {
    config.headers.set('Authorization', `token ${apiKey}:${apiSecret}`);
  }
  if (csrfToken && (config.method ?? 'get').toLowerCase() !== 'get') {
    config.headers.set('X-Frappe-CSRF-Token', csrfToken);
  }
  return config;
});

/** A network/server failure with a message worth putting in front of a user. */
export class ApiError extends Error {
  readonly status: number;
  readonly detail?: unknown;

  constructor(message: string, status: number, detail?: unknown) {
    super(message);
    this.name = 'ApiError';
    this.status = status;
    this.detail = detail;
  }
}

/*
 * Every response carries the server's clock in its `Date` header, so the
 * offset is learned from ordinary traffic rather than a dedicated request.
 * Read it on failures too: a 403 is as good a clock reading as a 200, and the
 * deadlines it feeds must not go stale just because a call went wrong.
 */
http.interceptors.response.use(
  (r) => {
    noteServerDate(r.headers?.date as string | undefined);
    return r;
  },
  (error: AxiosError) => {
    noteServerDate(error.response?.headers?.date as string | undefined);
    return Promise.reject(toApiError(error));
  },
);

/**
 * Frappe reports failures in several shapes — `exception`, `_server_messages`
 * (a JSON string of JSON strings), or a plain `message`. Dig out the first
 * readable sentence rather than showing the user a stack trace.
 */
export function toApiError(error: unknown): ApiError {
  if (error instanceof ApiError) return error;

  if (axios.isAxiosError(error)) {
    const status = error.response?.status ?? 0;
    const data = error.response?.data as Record<string, unknown> | undefined;

    if (!error.response) {
      return new ApiError('Cannot reach the server. Check your connection.', 0, error.message);
    }

    const serverMessages = data?._server_messages;
    if (typeof serverMessages === 'string') {
      try {
        const parsed = JSON.parse(serverMessages) as string[];
        const first = parsed[0];
        const inner = typeof first === 'string' ? JSON.parse(first) : first;
        const msg = (inner as { message?: string })?.message;
        if (msg) return new ApiError(stripHtml(msg), status, data);
      } catch {
        /* fall through to the other shapes */
      }
    }

    const exc = data?.exception;
    if (typeof exc === 'string' && exc.trim()) {
      // "frappe.exceptions.ValidationError: Rate is locked" -> the tail.
      const tail = exc.split(':').slice(1).join(':').trim();
      return new ApiError(stripHtml(tail || exc), status, data);
    }

    const message = data?.message;
    if (typeof message === 'string' && message.trim()) {
      return new ApiError(stripHtml(message), status, data);
    }

    // 401 and 403 are different problems and sending the user to the login
    // screen for a 403 wastes their time: signing in again cannot grant a
    // permission their ERPNext account does not have.
    if (status === 401) {
      return new ApiError('Your session has expired. Please sign in again.', status, data);
    }
    if (status === 403) {
      return new ApiError(
        'Your ERPNext account does not have permission to read this. Ask an administrator to ' +
          'grant your user read access to it in Role Permissions Manager.',
        status,
        data,
      );
    }
    return new ApiError(`Request failed (${status}).`, status, data);
  }

  if (error instanceof Error) return new ApiError(error.message, 0);
  return new ApiError('Something went wrong.', 0, error);
}

function stripHtml(s: string): string {
  return s.replace(/<[^>]*>/g, '').trim();
}

/** Scrape the CSRF token Frappe embeds in its desk boot payload. */
export async function fetchCsrfToken(): Promise<void> {
  try {
    const { data } = await http.get<string>('/', { responseType: 'text' });
    const match = /csrf_token"\s*:\s*"([^"]+)"/.exec(String(data));
    if (match?.[1]) setCredentials({ csrfToken: match[1] });
  } catch {
    /* token auth does not need CSRF; ignore */
  }
}

export async function request<T>(config: AxiosRequestConfig): Promise<T> {
  const { data } = await http.request<T>(config);
  return data;
}

// ===========================================================================
// 2. FRAPPE REST
// ===========================================================================
//
// Frappe wants `fields` and `filters` as JSON-encoded *strings* in the query,
// not as normal params — encoding them by hand at every call site is where bugs
// come from, so it happens once, here.

export type FilterOperator =
  | '=' | '!=' | '>' | '<' | '>=' | '<='
  | 'like' | 'not like' | 'in' | 'not in' | 'between' | 'is' | 'Timespan';

/** `['status', '=', 'approved']` */
export type Filter = [field: string, op: FilterOperator, value: unknown];

export interface ListOptions {
  fields?: string[];
  filters?: Filter[];
  orderBy?: string;
  /** 0 fetches every row. Frappe's own default is 20. */
  limit?: number;
  start?: number;
}

function resourceUrl(doctype: string, name?: string): string {
  const base = `/api/resource/${encodeURIComponent(doctype)}`;
  return name ? `${base}/${encodeURIComponent(name)}` : base;
}

export async function listDocs<T>(doctype: string, options: ListOptions = {}): Promise<T[]> {
  const params: Record<string, string | number> = {};
  if (options.fields?.length) params.fields = JSON.stringify(options.fields);
  if (options.filters?.length) params.filters = JSON.stringify(options.filters);
  if (options.orderBy) params.order_by = options.orderBy;
  if (options.limit != null) params.limit_page_length = options.limit;
  if (options.start != null) params.limit_start = options.start;

  try {
    const { data } = await http.get<{ data: T[] }>(resourceUrl(doctype), { params });
    return data.data ?? [];
  } catch (e) {
    /*
     * Frappe fails the *whole* query with a 417 if a single requested field
     * does not exist on the doctype. One absent custom field therefore reads
     * exactly like an empty table, which is how a populated Employee list can
     * render as "no data".
     *
     * So ask again for everything the user is allowed to read and let the
     * mappers pick out what is present — a field the site has not got simply
     * arrives undefined, which every `to*` mapper already tolerates. Only the
     * explicit-field form can hit this, so there is nothing to retry when the
     * caller did not name any.
     */
    const status = toApiError(e).status;
    if (status !== 417 || !options.fields?.length) throw e;

    const retry = { ...params, fields: JSON.stringify(['*']) };
    const { data } = await http.get<{ data: T[] }>(resourceUrl(doctype), { params: retry });
    if (import.meta.env.DEV) {
      console.warn(
        `[manna] ${doctype}: a requested field does not exist on this site, so the query was ` +
          `re-issued with fields=["*"]. Requested: ${options.fields.join(', ')}`,
      );
    }
    return data.data ?? [];
  }
}

/**
 * Codes per request in `listDocsIn`. Item codes run to about 16 characters
 * once quoted and URL-encoded, so 100 of them is about 1.6 KB — well inside
 * the limit below even with a long field list beside it.
 */
const IN_CHUNK = 100;

/**
 * `listDocs` with an `in` filter over a list that may be long.
 *
 * Frappe Cloud refuses a request line over about 4 KB with a bare nginx
 * `400 Bad Request`, before Frappe or the login is ever consulted — measured
 * 24 September 2026: 240 item codes pass, 250 fail. The stock page joined
 * every warehouse row to its Item in one `name in (...)` and worked while the
 * warehouse held 130 rows; the sync began carrying every finished-goods item
 * on 18 September, the warehouse reached 443, and the page went blank with
 * nothing on screen to say why.
 *
 * So the list is split and the requests run side by side. The caller's other
 * filters go on every chunk.
 */
export async function listDocsIn<T>(
  doctype: string,
  field: string,
  values: string[],
  options: ListOptions = {},
): Promise<T[]> {
  const unique = [...new Set(values)];
  if (!unique.length) return [];
  const chunks: string[][] = [];
  for (let i = 0; i < unique.length; i += IN_CHUNK) chunks.push(unique.slice(i, i + IN_CHUNK));
  const pages = await Promise.all(
    chunks.map((chunk) =>
      listDocs<T>(doctype, {
        ...options,
        filters: [...(options.filters ?? []), [field, 'in', chunk]],
        limit: 0,
      }),
    ),
  );
  return pages.flat();
}

export async function getDoc<T>(doctype: string, name: string): Promise<T> {
  const { data } = await http.get<{ data: T }>(resourceUrl(doctype, name));
  return data.data;
}

export async function createDoc<T>(doctype: string, body: Record<string, unknown>): Promise<T> {
  const { data } = await http.post<{ data: T }>(resourceUrl(doctype), body);
  return data.data;
}

export async function updateDoc<T>(
  doctype: string,
  name: string,
  body: Record<string, unknown>,
): Promise<T> {
  const { data } = await http.put<{ data: T }>(resourceUrl(doctype, name), body);
  return data.data;
}

export async function deleteDoc(doctype: string, name: string): Promise<void> {
  await http.delete(resourceUrl(doctype, name));
}

export async function countDocs(doctype: string, filters: Filter[] = []): Promise<number> {
  const { data } = await http.get<{ message: number }>('/api/method/frappe.client.get_count', {
    params: { doctype, filters: JSON.stringify(filters) },
  });
  return data.message ?? 0;
}

/** Call a whitelisted server method. */
export async function callMethod<T>(
  method: string,
  args: Record<string, unknown> = {},
): Promise<T> {
  const { data } = await http.post<{ message: T }>(method, args);
  return data.message;
}

/**
 * How many order lines each item code has had in the last 180 days
 * (`manna_item_order_counts`, app/server/item_order_counts.py), for the
 * search boxes to list the most ordered first. Item codes and counts only.
 */
export async function readOrderCounts(): Promise<Record<string, number>> {
  if (USE_MOCK) return {};
  const m = await callMethod<{ counts?: Record<string, number> }>('/api/method/manna_item_order_counts');
  return m?.counts ?? {};
}

// ===========================================================================
// 3. AUTH
// ===========================================================================

async function login(email: string, password: string): Promise<User> {
  if (USE_MOCK) {
    const key = email.trim().toLowerCase();
    const user = getDb().users.find((u) => u.email.toLowerCase() === key);

    // Checked against the fixture credential map so signing in behaves the same
    // way it will against ERPNext — same failure, same message, no shortcut.
    // The message stays deliberately vague about *which* half was wrong.
    if (!user || MOCK_CREDENTIALS[key] !== password) {
      throw new Error('Incorrect email or password.');
    }
    saveSession(user);
    return delay(user, 150);
  }

  await http.post(METHOD.login, new URLSearchParams({ usr: email, pwd: password }), {
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
  });
  await fetchCsrfToken();
  const user = await fetchCurrentUser();
  saveSession(user);
  return user;
}

async function logout(): Promise<void> {
  if (!USE_MOCK) await http.post(METHOD.logout).catch(() => undefined);
  clearCredentials();
  try {
    localStorage.removeItem(SESSION_KEY);
  } catch {
    /* ignore */
  }
}

/** Restore the signed-in user on a page refresh. */
function restoreSession(): User | null {
  try {
    const raw = localStorage.getItem(SESSION_KEY);
    return raw ? (JSON.parse(raw) as User) : null;
  } catch {
    return null;
  }
}

function saveSession(user: User): void {
  try {
    localStorage.setItem(SESSION_KEY, JSON.stringify(user));
  } catch {
    /* ignore */
  }
}

/**
 * Is the restored session still a real one?
 *
 * `restoreSession` replays the signed-in user out of localStorage so a refresh
 * costs no round-trip, but the Frappe `sid` cookie expires on its own schedule
 * and nothing was checking it. The result, found 11 October 2026: a dashboard
 * that looked signed in — the sidebar named the user and their role — while
 * every read came back 403. The screen filled with "Insufficient Permission
 * for Sales Person" and zero customers, which reads as a broken ERPNext
 * permission and sent two people looking at Role Permissions Manager. The
 * session had simply lapsed.
 *
 * FAILS OPEN ON A NETWORK ERROR, CLOSED ONLY ON AN AUTHORITATIVE ANSWER.
 * This is a PWA; someone on a dead connection keeps their cached shell rather
 * than being thrown to a login page they cannot complete. But Frappe
 * answering "you are Guest" is not a hiccup, and neither is a 401/403 on this
 * endpoint — those end the session.
 */
async function validateSession(): Promise<boolean> {
  if (USE_MOCK) return true;
  try {
    const { data } = await http.get<{ message: string }>(METHOD.loggedUser);
    const who = (data?.message ?? '').trim();
    return who.length > 0 && who !== 'Guest';
  } catch (e) {
    const { status } = toApiError(e);
    // 0 is "could not reach the server at all" — keep the cached user.
    return !(status === 401 || status === 403);
  }
}

/**
 * Resolve the logged-in Frappe user into an app user.
 *
 * This deliberately mirrors `resolveMySalesPerson` + `resolveManagerContext` in
 * the field-sales app, because both apps run against the same site and must
 * agree on who someone is. Roles are NOT ERPNext role-list entries — they are
 * custom flags on `User` plus a `Sales Person` record linked by `custom_user`:
 *
 *   custom_is_production_manager = 1  → production_manager
 *   custom_is_stock_manager      = 1  → stock_manager   (new; see doctype doc)
 *   custom_is_hr                 = 1  → hr              (new; see doctype doc)
 *   custom_managed_team          set  → sales_manager
 *
 * A plain Sales Person with none of these flags is a field rep. They belong to
 * the field-sales app and get no role here — so rather than falling back to
 * some default, this refuses the sign-in outright. Silently admitting them
 * would be the one mistake with real consequences: a rep on the production
 * board, or in the approval queue.
 */
/**
 * Is a Frappe flag switched on?
 *
 * A Check field arrives as `1`, but the same idea modelled as Data or Select
 * arrives as `"1"`, `"Yes"` or `"true"` — and a strict `=== 1` silently refuses
 * a user whose flag is plainly set. Anything falsy, `0`, `"0"` or `"No"` stays
 * off; nothing else is treated as permission.
 */
function isSet(value: unknown): boolean {
  if (value === 1 || value === true) return true;
  if (typeof value === 'string') {
    return ['1', 'yes', 'true', 'y'].includes(value.trim().toLowerCase());
  }
  return false;
}

/** Dev-only diagnostic: which `custom_*` fields this User actually carries. */
function describeRoleFlags(u: Record<string, unknown>): string {
  const flags = Object.keys(u)
    .filter((k) => k.startsWith('custom_'))
    .map((k) => `${k}=${JSON.stringify(u[k])}`);
  return flags.length
    ? `\n\n[dev] custom fields on this User: ${flags.join(', ')}`
    : '\n\n[dev] this User record carries no custom_* fields at all.';
}

async function fetchCurrentUser(): Promise<User> {
  const { data } = await http.get<{ message: string }>(METHOD.loggedUser);
  const email = data.message;

  const { data: doc } = await http.get<{
    data: Record<string, unknown> & {
      name: string;
      full_name?: string;
      custom_managed_team?: string;
      custom_production_company?: string;
    };
  }>(`/api/resource/User/${encodeURIComponent(email)}`);

  const u = doc.data;

  // The rep identity, if this login has one. `is_group=0` excludes the
  // roll-up nodes in the Sales Person tree.
  const salesPersons = await listDocs<{
    name: string;
    custom_company?: string;
    custom_team_manager?: string;
  }>(
    DOCTYPE.salesPerson,
    {
      fields: ['name', 'sales_person_name', 'custom_company', 'custom_team_manager'],
      filters: [
        ['is_group', '=', 0],
        ['custom_user', '=', email],
      ],
      limit: 1,
    },
  ).catch(() => []);

  const salesPerson = salesPersons[0]?.name;
  const managedTeam = String(u[USER_FIELD.managedTeam] ?? '').trim();

  /*
   * A sales manager is recognised from their own Sales Person record.
   *
   * `User.custom_managed_team` is documented but does not exist here. Team
   * membership lives on `Sales Person.custom_team_manager`, which holds a
   * SHORT token — `Pareeth` — while the manager's record is named
   * `Pareeth Kb`. So the test is whether their own name begins with their own
   * token; a rep's never does. Matching the token against the full name finds
   * no reports and locks the manager out, which is exactly what happened.
   */
  const myToken = (salesPersons[0]?.custom_team_manager ?? '').trim().toLowerCase();
  const managesTeam =
    Boolean(myToken) && (salesPerson ?? '').trim().toLowerCase().startsWith(myToken);

  let role: Role | null = null;
  // The Managing Director comes first: their login is the rates screen and
  // nothing else, so no other flag on the same user may take them elsewhere.
  // The accountant next, for the same reason — his login is the Manna Treads
  // orders screen (26 Sep 2026), and a team or GM flag must not hand him
  // approve buttons.
  // The GM outranks the rest: they are who the other roles escalate to, and
  // they carry exemptions nobody else does.
  if (isSet(u[USER_FIELD.isManagingDirector])) role = 'managing_director';
  else if (isSet(u[USER_FIELD.isAccountant])) role = 'accountant';
  else if (isSet(u[USER_FIELD.isGeneralManager])) role = 'general_manager';
  else if (isSet(u[USER_FIELD.isHr])) role = 'hr';
  else if (isSet(u[USER_FIELD.isAccountsStaff])) role = 'accounts_staff';
  else if (isSet(u[USER_FIELD.isStockManager])) role = 'stock_manager';
  else if (isSet(u[USER_FIELD.isProductionManager])) role = 'production_manager';
  else if (managedTeam || managesTeam) role = 'sales_manager';

  if (!role) {
    // Nothing is guessed here on purpose: admitting an unrecognised login into
    // some default role is the one mistake with real consequences — a rep on
    // the production board, or in the approval queue.
    //
    // But a refusal that cannot be diagnosed is its own problem, so in dev the
    // message names the `custom_*` fields the User record actually carries.
    // That is schema, not data, and it never ships to production.
    throw new Error(
      (salesPerson
        ? 'Sales Reps work in the field-sales app. This login has no access to the Sales & Production module.'
        : 'This login has no role in the Sales & Production module. Contact the Sales Manager.') +
        (import.meta.env.DEV ? describeRoleFlags(u) : ''),
    );
  }

  return {
    id: u.name,
    name: u.full_name || email,
    email,
    role,
    salesPerson,
    productionUnit:
      (u[USER_FIELD.productionCompany] as string | undefined) || salesPersons[0]?.custom_company,
    salesCompany: salesPersons[0]?.custom_company,
    /*
     * Kept even when `role` came out as something else. Renjith is flagged a
     * production manager and also manages the UAE sales team; the flag wins the
     * role, so without this he would have no route to his own reps.
     *
     * Except for the accountant (26 Sep 2026): a managed team is what opens the
     * team and approval screens (`screensForUser`), and his login is the Manna
     * Treads orders screen alone, whatever else his User or Sales Person says.
     */
    managedTeam:
      role === 'accountant' ? undefined : managedTeam || (managesTeam ? myToken : undefined),
  };
}

// ===========================================================================
// 4. CATALOG
// ===========================================================================

async function listProducts(): Promise<Product[]> {
  if (USE_MOCK) return delay(getDb().products.filter((p) => p.active));

  try {
    // Preferred path: the site has the tread-rubber custom fields, so category
    // and the weight figures come straight off the Item.
    const rows = await listDocs<Record<string, unknown>>(DOCTYPE.item, {
      fields: [
        'name', 'item_name', 'stock_uom', 'standard_rate', 'gst_hsn_code', 'disabled',
        ITEM_FIELD.category,
        ITEM_FIELD.weightPerBelt,
        ITEM_FIELD.beltsPerRoll,
        ITEM_FIELD.weightPerRoll,
        ITEM_FIELD.packLitres,
      ],
      filters: [
        ['disabled', '=', 0],
        // The Item master spells these `Precured`/`HOT`/…, not `PCTR`/`CTR`/….
        // Filtering by the order-line codes matched nothing and returned an
        // empty catalogue that read as a permissions failure.
        [ITEM_FIELD.category, 'in', ITEM_CATEGORIES as unknown as string[]],
      ],
      limit: 0,
    });
    return rows.map(toProduct);
  } catch (e) {
    // The custom fields have not been created yet, so Frappe rejects the whole
    // query. Fall back to the same Item query the field-sales app uses and
    // infer the category from the item's own naming, so reps see the real
    // catalogue instead of an empty screen. Weight figures will be missing
    // until the fields exist — those rows cannot be priced and say so.
    const status = toApiError(e).status;
    if (status !== 417 && status !== 500) throw e;

    const rows = await listDocs<Record<string, unknown>>(DOCTYPE.item, {
      fields: ['name', 'item_name', 'stock_uom', 'standard_rate', 'item_group', 'disabled'],
      filters: [
        ['disabled', '=', 0],
        ['is_sales_item', '=', 1],
      ],
      limit: 0,
    });

    return rows
      .map((row) => {
        const category = inferCategory(
          `${row.name ?? ''} ${row.item_name ?? ''} ${row.item_group ?? ''}`,
        );
        return category ? toProduct({ ...row, [ITEM_FIELD.category]: category }) : null;
      })
      .filter((p): p is Product => p !== null);
  }
}

/**
 * Best-effort category from an item's code, name or group, for sites that have
 * not had `custom_product_category` created yet. Order matters: "precured"
 * must be tested before the bare "tread" that both tread types share.
 */
function inferCategory(text: string): ProductCategory | null {
  const t = text.toLowerCase();
  if (/\bvulcan/.test(t) || /\bvs[-\s]/.test(t) || /solution/.test(t)) return 'VS';
  if (/bonding|\bgum\b|\bbg[-\s]/.test(t)) return 'BG';
  if (/precured|\bpctr\b|\bptr\b/.test(t)) return 'PCTR';
  // Hot-process tread rubber IS the conventional product. The FG import of
  // 10 Sep 2026 named all 206 HOT-group items "TREAD RUBBER  HOT <grade>
  // <size>" and put ~254 more of the same in the FG group, none of which say
  // "conventional" anywhere — so without this, 498 of the 1,656 new items
  // reached a rep with no category at all.
  //
  // Safe after the precured test above: an item naming both wins as PCTR,
  // which is the right precedence.
  if (/conventional|\bctr\b|\bhot\b/.test(t)) return 'CTR';
  return null;
}

function toProduct(row: Record<string, unknown>): Product {
  const n = (k: string): number | undefined => {
    const v = row[k];
    return typeof v === 'number' && Number.isFinite(v) ? v : undefined;
  };
  // Vulcanising solution ships in 10 L and 30 L tins; `custom_pack_litres` is
  // where the site records which. There is no `custom_tin_size` field.
  const tin = n(ITEM_FIELD.packLitres);
  // The one place the `custom_avg_weight_per_roll` misnomer is unpicked: it is
  // a per-belt figure, and whichever of the three weights the master omits is
  // derived from the other two.
  const weights = normaliseWeights({
    weightPerBelt: n(ITEM_FIELD.weightPerBelt),
    beltsPerRoll: n(ITEM_FIELD.beltsPerRoll),
    weightPerRoll: n(ITEM_FIELD.weightPerRoll),
  });
  const raw = String(row[ITEM_FIELD.category] ?? '').trim();
  /*
   * The stored category first, then the name.
   *
   * `custom_product_category` is empty on all 1,656 items of the FG import and
   * on all but 4 of the 2,318 on the site, so the name is not a rare fallback
   * — it is the normal path. Before this, a blank category produced a blank
   * `category`, and a product with no category prices by no rule at all.
   *
   * The name is read with the item group appended, because the group carries
   * the grade ("FG - TRP - Black Pearl") when the name alone is terse.
   */
  const inferred = inferCategory(
    `${String(row.item_name ?? '')} ${String(row.name ?? '')} ${String(row.item_group ?? '')}`,
  );
  return {
    code: String(row.name),
    name: String(row.item_name ?? row.name),
    // Translated from the Item vocabulary; a value already in the order-line
    // vocabulary (the inferred fallback path) passes through unchanged.
    category: (ITEM_CATEGORY_TO_LINE[raw as keyof typeof ITEM_CATEGORY_TO_LINE] ??
      (raw || undefined) ??
      inferred ??
      'PCTR') as ProductCategory,
    ...weights,
    tinSize: tin === 10 || tin === 30 ? tin : undefined,
    defaultRate: n('standard_rate'),
    hsnCode: row.gst_hsn_code ? String(row.gst_hsn_code) : undefined,
    active: !row.disabled,
  };
}

/** Customers for a rep; managers pass no `salesPerson` and get everyone. */
async function listCustomers(salesPerson?: string): Promise<Customer[]> {
  if (USE_MOCK) {
    const all = getDb().customers;
    return delay(salesPerson ? all.filter((c) => c.assignedReps.includes(salesPerson)) : all);
  }

  // Field list mirrors the field-sales app's `getCustomers`, plus the proforma
  // details. `custom_destination` is the only one that may not exist yet, so it
  // is requested optimistically and falls back to `territory` in the mapper.
  const fields = [
    'name',
    'customer_name',
    'territory',
    'customer_group',
    'primary_address',
    'email_id',
    CUSTOMER_FIELD.gstin,
    CUSTOMER_FIELD.destination,
    CUSTOMER_FIELD.outstanding,
    CUSTOMER_FIELD.creditLimit,
    CUSTOMER_FIELD.assignedReps,
    CUSTOMER_FIELD.phone,
    // Needed by the route gate: an order cannot be started without one.
    SALES_CUSTOMER_FIELD.route,
  ];

  // `custom_assigned_reps` is pipe-delimited, matching the field-sales app.
  const filters: Filter[] = salesPerson
    ? [[CUSTOMER_FIELD.assignedReps, 'like', `%|${salesPerson}|%`]]
    : [];

  const rows = await listDocs<Record<string, unknown>>(DOCTYPE.customer, {
    fields,
    filters,
    orderBy: 'customer_name asc',
    limit: 0,
  }).catch(async (e: unknown) => {
    // A missing custom field makes Frappe reject the whole query. Retry with
    // only the fields the live site is known to have, so an incomplete ERPNext
    // setup degrades to fewer columns instead of an empty screen.
    if (toApiError(e).status !== 417 && toApiError(e).status !== 500) throw e;
    return listDocs<Record<string, unknown>>(DOCTYPE.customer, {
      fields: ['name', 'customer_name', 'territory', CUSTOMER_FIELD.outstanding, CUSTOMER_FIELD.creditLimit, CUSTOMER_FIELD.assignedReps, SALES_CUSTOMER_FIELD.route],
      filters,
      orderBy: 'customer_name asc',
      limit: 0,
    });
  });

  return rows.map(toCustomer);
}

function toCustomer(row: Record<string, unknown>): Customer {
  const reps = String(row[CUSTOMER_FIELD.assignedReps] ?? '')
    .split('|')
    .map((s) => s.trim())
    .filter(Boolean);
  const territory = String(row.territory ?? '').trim();
  return {
    id: String(row.name),
    name: String(row.customer_name ?? row.name),
    // Production sees this instead of the customer, so it must never be blank.
    destination:
      String(row[CUSTOMER_FIELD.destination] ?? '').trim() || territory || '—',
    address: String(row.primary_address ?? ''),
    gstin: String(row[CUSTOMER_FIELD.gstin] ?? ''),
    state: territory,
    phone: row[CUSTOMER_FIELD.phone] ? String(row[CUSTOMER_FIELD.phone]) : undefined,
    email: row.email_id ? String(row.email_id) : undefined,
    outstandingBalance: Number(row[CUSTOMER_FIELD.outstanding] ?? 0),
    creditLimit: Number(row[CUSTOMER_FIELD.creditLimit] ?? 0),
    assignedReps: reps,
    /*
     * Deliberately NOT falling back to `destination` or `territory`. An order
     * cannot be started without a route, and substituting a plausible-looking
     * value would let 258 routeless customers be ordered for and then found
     * undeliverable.
     */
    route: str(row[SALES_CUSTOMER_FIELD.route]),
  };
}

async function getCustomer(id: string): Promise<Customer | undefined> {
  const all = await listCustomers();
  return all.find((c) => c.id === id);
}

/** Credit headroom, used before the manager approves an order (2.1). */
export interface CreditCheck {
  outstanding: number;
  limit: number;
  headroom: number;
  orderValue: number;
  /** True when this order would push the customer past their limit. */
  breaches: boolean;
  utilisation: number;
}

export function checkCredit(customer: Customer, orderValue: number): CreditCheck {
  const headroom = customer.creditLimit - customer.outstandingBalance;
  return {
    outstanding: customer.outstandingBalance,
    limit: customer.creditLimit,
    headroom,
    orderValue,
    breaches: orderValue > headroom,
    utilisation:
      customer.creditLimit > 0 ? customer.outstandingBalance / customer.creditLimit : 0,
  };
}

// ===========================================================================
// 5. NOTIFICATIONS
// ===========================================================================
//
// One append-only stream, filtered per role on read. Critical alerts carry
// `requiresAck`: a post-approval item change (3.3) is not merely shown to the
// Production Manager, it sits at the top of their screen until they explicitly
// acknowledge it. That is the only way "no order change is ever missed on the
// floor" holds when the floor is busy.

export interface NewNotification {
  kind: NotificationKind;
  severity?: NotificationSeverity;
  title: string;
  body: string;
  audience: Role[];
  audienceUserId?: string;
  orderId?: string;
  itemCode?: string;
  requiresAck?: boolean;
}

const DEFAULT_SEVERITY: Record<NotificationKind, NotificationSeverity> = {
  order_submitted: 'info',
  order_approved: 'info',
  order_rejected: 'warning',
  order_edited_post_approval: 'critical',
  sent_to_sap: 'info',
  delivery_date_changed: 'warning',
  stage_advanced: 'info',
  order_dispatched: 'info',
  orders_grouped: 'info',
  min_stock_low: 'warning',
  min_stock_replenished: 'info',
  edit_freeze_imminent: 'warning',
  leave_applied: 'info',
  leave_decided: 'info',
  attendance_unmarked: 'warning',
};

/**
 * Raise a notification. Called from inside the other Api methods rather than
 * from components, so an event can never be published without the state change
 * that caused it.
 */
function emit(input: NewNotification): AppNotification {
  const notification: AppNotification = {
    id: uid('NTF'),
    kind: input.kind,
    severity: input.severity ?? DEFAULT_SEVERITY[input.kind],
    title: input.title,
    body: input.body,
    audience: input.audience,
    audienceUserId: input.audienceUserId,
    orderId: input.orderId,
    itemCode: input.itemCode,
    createdAt: nowIso(),
    requiresAck: input.requiresAck,
  };

  if (USE_MOCK) {
    mutate((d) => d.notifications.unshift(notification));
    return notification;
  }

  // Fire-and-forget on the live backend: a failed notification must never take
  // down the write that produced it.
  void createDoc(DOCTYPE.notification, notification as unknown as Record<string, unknown>).catch(
    () => undefined,
  );
  return notification;
}

/** Everything addressed to this user, newest first. */
async function listNotifications(user: User): Promise<AppNotification[]> {
  if (USE_MOCK) {
    const rows = getDb()
      .notifications.filter(
        (n) =>
          n.audience.includes(user.role) &&
          (!n.audienceUserId || n.audienceUserId === user.id),
      )
      .slice(0, 200);
    return delay(rows, 80);
  }

  const rows = await listDocs<AppNotification>(DOCTYPE.notification, {
    filters: [['audience', 'like', `%${user.role}%`]],
    orderBy: 'creation desc',
    limit: 200,
  });
  return rows.filter((n) => !n.audienceUserId || n.audienceUserId === user.id);
}

async function markNotificationRead(id: string): Promise<void> {
  if (USE_MOCK) {
    mutate((d) => {
      const n = d.notifications.find((x) => x.id === id);
      if (n && !n.readAt) n.readAt = nowIso();
    });
    return;
  }
  await updateDoc(DOCTYPE.notification, id, { readAt: nowIso() });
}

async function markAllNotificationsRead(user: User): Promise<void> {
  if (USE_MOCK) {
    mutate((d) => {
      const at = nowIso();
      d.notifications.forEach((n) => {
        const mine =
          n.audience.includes(user.role) &&
          (!n.audienceUserId || n.audienceUserId === user.id);
        if (mine && !n.readAt) n.readAt = at;
      });
    });
    return;
  }
  const rows = await listNotifications(user);
  await Promise.all(
    rows
      .filter((n) => !n.readAt)
      .map((n) => updateDoc(DOCTYPE.notification, n.id, { readAt: nowIso() })),
  );
}

/**
 * Acknowledge a must-ack alert. Distinct from "read": reading is passive,
 * acknowledging is the Production Manager saying "I have seen this change and
 * the floor knows about it".
 */
async function acknowledgeNotification(id: string): Promise<AppNotification | undefined> {
  if (USE_MOCK) {
    return mutate((d) => {
      const n = d.notifications.find((x) => x.id === id);
      if (n) {
        n.ackedAt = nowIso();
        n.readAt = n.readAt ?? n.ackedAt;
      }
      return clone(n);
    });
  }
  const at = nowIso();
  return updateDoc<AppNotification>(DOCTYPE.notification, id, { ackedAt: at, readAt: at });
}

export function unreadCount(rows: AppNotification[]): number {
  return rows.filter((n) => !n.readAt).length;
}

export function pendingAcks(rows: AppNotification[]): AppNotification[] {
  return rows.filter((n) => n.requiresAck && !n.ackedAt);
}

// ===========================================================================
// 6. STOCK  (see `listMinimumStock`, further down)
// ===========================================================================
//
// This section held a *minimum-stock ledger*: a shared pool per item, soft
// reservations written the moment a rep keyed a quantity, holds that expired
// on an abandoned tab, low-stock alerts against a per-item threshold, and
// replenishment production orders raised and received onto the shelf. It was
// removed on 17 September 2026 along with the doctypes behind it.
//
// Two reasons, both checked against the live site:
//
//   * **It was not working.** `Manna Minimum Stock Item` has no `onHand` or
//     `threshold` field, so `MinStockItem` read `undefined` for both. The
//     low-stock alert and every fill meter built on it were comparing nothing
//     to nothing. Separately, all 129 rows carried a minimum of zero.
//   * **SAP owns the booking.** A sales order in SAP commits its lines when it
//     is placed, and `Sync-HitechStockToTreads.ps1` writes back what is left.
//     An ERPNext reservation on top deducted the same roll a second time.
//
// What replaced it is one read — `listMinimumStock`, in the sales section —
// returning available-to-promise per item, and nothing that writes.

/**
 * Swallow "this doctype does not exist yet" and return a default. Any other
 * failure — a real outage, a permission problem — still propagates, because
 * silently showing an empty list for those would hide a genuine fault.
 */
function ifMissing<T>(fallback: T, what = 'a doctype') {
  return (e: unknown): T => {
    const err = toApiError(e);
    if (err.status === 404 || err.status === 417) {
      // Silent in production — an unbuilt doctype is an expected state there.
      // Loud in dev, because "empty list" and "this does not exist" look
      // identical on screen and that has already cost an afternoon.
      if (import.meta.env.DEV) {
        console.warn(
          `[manna] ${what} is missing on this site (HTTP ${err.status}) — rendering as empty. ` +
            `${err.message}`,
        );
      }
      return fallback;
    }
    throw e;
  };
}

// ===========================================================================
// 7. ORDERS
// ===========================================================================
//
// Every state change routes through here so three things always happen together
// and can never drift apart:
//   1. the order document is updated,
//   2. a timeline entry is appended (the audit trail every role reads), and
//   3. the right people are notified.
//
// The two invariants from `domain/orderRules` are re-checked here rather than
// trusted from the UI — a screen that forgets to disable a button still cannot
// move a locked rate or edit an approved order.

export interface OrderQuery {
  repId?: string;
  status?: OrderStatus[];
  customerId?: string;
  /** Hide orders already folded into a weekly group (3.4). */
  excludeGrouped?: boolean;
}

async function listOrders(query: OrderQuery = {}): Promise<Order[]> {
  if (USE_MOCK) {
    let rows = getDb().orders;
    if (query.repId) rows = rows.filter((o) => o.repId === query.repId);
    if (query.customerId) rows = rows.filter((o) => o.customerId === query.customerId);
    if (query.status?.length) rows = rows.filter((o) => query.status!.includes(o.status));
    if (query.excludeGrouped) rows = rows.filter((o) => !o.weeklyGroupId);
    rows = [...rows].sort((a, b) => b.createdAt.localeCompare(a.createdAt));
    return delay(rows);
  }

  const filters: Filter[] = [];
  if (query.repId) filters.push(['custom_sales_person', '=', query.repId]);
  if (query.status?.length) filters.push(['custom_sales_status', 'in', query.status]);
  if (query.customerId) filters.push(['customer', '=', query.customerId]);
  return listDocs<Order>(DOCTYPE.salesOrder, {
    filters,
    orderBy: 'creation desc',
    limit: 0,
  });
}

async function getOrder(id: string): Promise<Order | undefined> {
  if (USE_MOCK) return delay(getDb().orders.find((o) => o.id === id), 80);
  const rows = await listDocs<Order>(DOCTYPE.salesOrder, { filters: [['name', '=', id]] });
  return rows[0];
}

/** What the Production Manager is allowed to load (3.1). */
async function listForProduction(): Promise<Order[]> {
  return listOrders({ status: ['approved', 'in_production'], excludeGrouped: true });
}

async function listAwaitingApproval(): Promise<Order[]> {
  return listOrders({ status: ['pending_approval'] });
}

export interface CreateOrderInput {
  customerId: string;
  customerName: string;
  destination: string;
  deliveryDate: string;
  items: Array<Omit<OrderItem, 'id' | 'rateLocked'>>;
  generateProforma: boolean;
  notes?: string;
  user: User;
}

/**
 * Raise a new order.
 *
 * `createdAt` is stamped here, once, and is never written again by anything in
 * this module — it is the reference point the whole audit trail hangs off
 * (1.7, 3.2).
 */
async function createOrder(input: CreateOrderInput): Promise<Order> {
  const orderNo = USE_MOCK ? nextOrderNo() : '';
  const createdAt = nowIso();

  const order: Order = {
    id: orderNo || uid('SO'),
    orderNo: orderNo || 'pending',
    customerId: input.customerId,
    customerName: input.customerName,
    destination: input.destination,
    repId: input.user.id,
    repName: input.user.name,
    status: 'pending_approval',
    items: input.items.map((it) => ({ ...it, id: uid('IT'), rateLocked: false })),
    deliveryDate: input.deliveryDate,
    createdAt,
    proformaGenerated: input.generateProforma,
    proformaNo: input.generateProforma ? `PF-${(orderNo || '').replace(/^SO-/, '')}` : undefined,
    notes: input.notes,
    timeline: [
      timelineEntry(
        input.user,
        'Order created',
        `${input.items.length} item(s) · delivery ${formatDate(input.deliveryDate)}`,
      ),
      timelineEntry(
        input.user,
        'Sent for approval',
        input.generateProforma ? 'Proforma generated' : 'Raised without a proforma',
      ),
    ],
  };

  if (USE_MOCK) {
    mutate((d) => d.orders.unshift(order));
  } else {
    await createDoc(DOCTYPE.salesOrder, order as unknown as Record<string, unknown>);
  }

  emit({
    kind: 'order_submitted',
    title: `New order ${order.orderNo} needs approval`,
    body: `${input.user.name} raised ${formatMoney(orderTotal(order.items))} for ${input.customerName}. Delivery ${formatDate(input.deliveryDate)}.`,
    audience: ['sales_manager'],
    orderId: order.id,
  });

  return clone(order);
}

/**
 * Replace an order's lines.
 *
 * Refuses once the order is approved, and silently preserves every locked rate:
 * even if the caller passes a different `finalRate`, the stored one wins (2.2).
 * A change made after approval raises a must-acknowledge alert to the floor
 * (3.3).
 */
async function updateOrderItems(
  orderId: string,
  items: OrderItem[],
  user: User,
  note?: string,
): Promise<Order> {
  const existing = await requireOrder(orderId);

  const permission = canEditItems(existing, user);
  if (!permission.allowed) throw new Error(permission.message);

  const previousById = new Map(existing.items.map((i) => [i.id, i]));
  const merged = items.map((incoming) => {
    const prev = previousById.get(incoming.id);
    if (prev && isRateLocked(prev, existing)) {
      // The rate is settled; accept every other change to the line.
      return {
        ...incoming,
        quotedRate: prev.quotedRate,
        finalRate: prev.finalRate,
        rateLocked: true,
      };
    }
    return incoming;
  });

  const postApproval = isPostApprovalEdit(existing);
  const summary = describeItemDiff(existing.items, merged);

  const updated = await persistOrder(orderId, (o) => {
    o.items = merged;
    o.timeline.push(
      timelineEntry(
        user,
        postApproval ? 'Items changed after approval' : 'Items updated',
        note ?? summary,
        postApproval,
      ),
    );
  });

  if (postApproval) {
    emit({
      kind: 'order_edited_post_approval',
      severity: 'critical',
      title: `⚠ ${updated.orderNo} changed after approval`,
      body: `${user.name} changed this order while it is on the floor. ${summary} Acknowledge so the line knows.`,
      audience: ['production_manager'],
      orderId,
      requiresAck: true,
    });
  }

  return updated;
}

export interface ApproveInput {
  orderId: string;
  user: User;
  /** Final rate per item id. Anything omitted keeps the rep's quote (2.2). */
  finalRates: Record<string, number>;
  /** Per-item fulfilment decision (2.3). */
  sources: Record<string, FulfilmentSource>;
}

/**
 * Sales Manager approval — the point of no return for rates.
 *
 * Every line comes out with `rateLocked: true`. Lines routed to minimum stock
 * draw their quantity down immediately (3.5).
 */
async function approveOrder(input: ApproveInput): Promise<Order> {
  const existing = await requireOrder(input.orderId);
  const permission = canApprove(existing, input.user);
  if (!permission.allowed) throw new Error(permission.message);

  const at = nowIso();
  const updated = await persistOrder(input.orderId, (o) => {
    o.items = o.items.map((it) => ({
      ...it,
      finalRate: input.finalRates[it.id] ?? it.finalRate ?? it.quotedRate,
      rateLocked: true,
      source: input.sources[it.id] ?? it.source ?? 'new_production',
      stage: it.stage ?? firstStage(it.category),
    }));
    o.status = 'approved';
    o.approvedAt = at;
    o.approvedBy = input.user.name;
    o.timeline.push(
      timelineEntry(
        input.user,
        'Approved',
        `Rates finalised and locked · ${o.items.length} line(s) released to production`,
      ),
    );
  });

  // No rep-facing copy: the Sales Manager who approved it is the only audience
  // this app has, and telling the rep is the field-sales app's job.
  emit({
    kind: 'order_approved',
    title: `New job released: ${updated.orderNo}`,
    body: `${updated.destination} · delivery ${formatDate(effectiveDeliveryDate(updated))} · ${updated.items.length} line(s).`,
    audience: ['production_manager'],
    orderId: updated.id,
  });

  return updated;
}

async function rejectOrder(orderId: string, reason: string, user: User): Promise<Order> {
  const existing = await requireOrder(orderId);
  const permission = canApprove(existing, user);
  if (!permission.allowed) throw new Error(permission.message);

  const updated = await persistOrder(orderId, (o) => {
    o.status = 'rejected';
    o.rejectionReason = reason;
    o.timeline.push(timelineEntry(user, 'Rejected', reason));
  });

  // As with approval, the rejection reason goes back to the rep through the
  // field-sales app — there is nobody here left to tell.
  return updated;
}

/**
 * Production reschedules delivery (3.2). The rep is told, because the date they
 * promised the customer has just moved under them.
 */
async function changeDeliveryDate(
  orderId: string,
  newDate: string,
  reason: string,
  user: User,
): Promise<Order> {
  const existing = await requireOrder(orderId);
  const from = effectiveDeliveryDate(existing);
  const direction = newDate > from ? 'postponed' : 'preponed';

  const updated = await persistOrder(orderId, (o) => {
    o.revisedDeliveryDate = newDate;
    o.deliveryDateHistory = [
      ...(o.deliveryDateHistory ?? []),
      { from, to: newDate, changedAt: nowIso(), changedBy: user.name, reason },
    ];
    o.timeline.push(
      timelineEntry(
        user,
        `Delivery ${direction}`,
        `${formatDate(from)} → ${formatDate(newDate)} · ${reason}`,
      ),
    );
  });

  emit({
    kind: 'delivery_date_changed',
    severity: 'warning',
    title: `${updated.orderNo} delivery ${direction}`,
    body: `${formatDate(from)} → ${formatDate(newDate)}. ${reason}`,
    audience: ['sales_manager'],
    orderId,
  });

  return updated;
}

/** Acknowledge a post-approval change on the order's own timeline (3.3). */
async function acknowledgeChange(
  orderId: string,
  timelineId: string,
  user: User,
): Promise<Order> {
  return persistOrder(orderId, (o) => {
    const row = o.timeline.find((t) => t.id === timelineId);
    if (row) {
      row.ackedAt = nowIso();
      row.ackedBy = user.name;
    }
  });
}

async function dispatchOrder(orderId: string, user: User): Promise<Order> {
  const existing = await requireOrder(orderId);
  if (!allItemsReady(existing.items)) {
    const pending = existing.items.filter((i) => !isTerminalStage(i.category, i.stage));
    throw new Error(
      `${pending.length} line(s) have not reached Ready for Dispatch yet: ${pending
        .map((i) => i.itemName)
        .join(', ')}.`,
    );
  }

  const updated = await persistOrder(orderId, (o) => {
    o.status = 'dispatched';
    o.dispatchedAt = nowIso();
    o.timeline.push(timelineEntry(user, 'Dispatched', `${o.items.length} line(s) left the plant`));
  });

  emit({
    kind: 'order_dispatched',
    title: `${updated.orderNo} dispatched`,
    body: `Sent to ${updated.destination}.`,
    audience: ['sales_manager'],
    orderId,
  });
  return updated;
}

// --- weekly grouping (3.4) -------------------------------------------------

export interface WeekBucket {
  customerId: string;
  customerName: string;
  weekStart: string;
  weekEnd: string;
  orders: Order[];
  totalValue: number;
}

/**
 * Dispatched-but-ungrouped orders, bucketed by customer and week — exactly the
 * compilation the Production Manager is asked to make (3.4).
 */
export function bucketForGrouping(orders: Order[]): WeekBucket[] {
  const buckets = new Map<string, WeekBucket>();

  orders
    .filter((o) => o.status === 'dispatched' && !o.weeklyGroupId)
    .forEach((o) => {
      const anchor = o.dispatchedAt?.slice(0, 10) ?? effectiveDeliveryDate(o);
      const weekStart = weekStartOf(anchor);
      const key = `${o.customerId}::${weekStart}`;
      const bucket = buckets.get(key) ?? {
        customerId: o.customerId,
        customerName: o.customerName,
        weekStart,
        weekEnd: weekEndOf(anchor),
        orders: [],
        totalValue: 0,
      };
      bucket.orders.push(o);
      bucket.totalValue += orderTotal(o.items);
      buckets.set(key, bucket);
    });

  return [...buckets.values()].sort((a, b) => b.weekStart.localeCompare(a.weekStart));
}

async function compileWeeklyGroup(bucket: WeekBucket, user: User): Promise<WeeklyGroup> {
  const group: WeeklyGroup = {
    id: uid('WG'),
    customerId: bucket.customerId,
    customerName: bucket.customerName,
    weekStart: bucket.weekStart,
    weekEnd: bucket.weekEnd,
    orderIds: bucket.orders.map((o) => o.id),
    compiledAt: nowIso(),
    compiledBy: user.name,
    totalValue: bucket.totalValue,
  };

  if (USE_MOCK) {
    mutate((d) => {
      d.weeklyGroups.unshift(group);
      d.orders.forEach((o) => {
        if (group.orderIds.includes(o.id)) {
          o.weeklyGroupId = group.id;
          o.status = 'grouped';
          o.timeline.push(
            timelineEntry(user, 'Compiled into weekly group', `Week of ${formatDate(group.weekStart)}`),
          );
        }
      });
    });
  } else {
    await createDoc(DOCTYPE.weeklyGroup, group as unknown as Record<string, unknown>);
    await Promise.all(
      group.orderIds.map((id) =>
        updateDoc(DOCTYPE.salesOrder, id, {
          custom_weekly_group: group.id,
          custom_sales_status: 'grouped',
        }),
      ),
    );
  }

  emit({
    kind: 'orders_grouped',
    title: `${bucket.orders.length} orders compiled for ${bucket.customerName}`,
    body: `Week of ${formatDate(group.weekStart)} · ${formatMoney(group.totalValue)}.`,
    audience: ['sales_manager'],
    orderId: group.orderIds[0],
  });

  return group;
}

async function listWeeklyGroups(): Promise<WeeklyGroup[]> {
  if (USE_MOCK) return delay(getDb().weeklyGroups, 60);
  return listDocs<WeeklyGroup>(DOCTYPE.weeklyGroup, {
    orderBy: 'compiledAt desc',
    limit: 0,
  }).catch(ifMissing([], DOCTYPE.weeklyGroup));
}

// --- order helpers ---------------------------------------------------------

async function requireOrder(id: string): Promise<Order> {
  const order = await getOrder(id);
  if (!order) throw new Error('That order no longer exists.');
  return order;
}

/** Apply a mutation to one order and return the fresh copy. */
async function persistOrder(orderId: string, fn: (o: Order) => void): Promise<Order> {
  if (USE_MOCK) {
    return mutate((d) => {
      const order = d.orders.find((o) => o.id === orderId);
      if (!order) throw new Error('That order no longer exists.');
      fn(order);
      return clone(order);
    });
  }
  const draft = clone(await requireOrder(orderId));
  fn(draft);
  return updateDoc<Order>(DOCTYPE.salesOrder, orderId, draft as unknown as Record<string, unknown>);
}

function timelineEntry(
  user: User,
  action: string,
  detail?: string,
  requiresAck = false,
): TimelineEntry {
  return {
    id: uid('TL'),
    at: nowIso(),
    actorId: user.id,
    actorName: user.name,
    actorRole: user.role,
    action,
    detail,
    requiresAck: requiresAck || undefined,
  };
}

/** A one-line, human summary of what changed — goes straight into the alert. */
function describeItemDiff(before: OrderItem[], after: OrderItem[]): string {
  const beforeById = new Map(before.map((i) => [i.id, i]));
  const afterById = new Map(after.map((i) => [i.id, i]));

  const added = after.filter((i) => !beforeById.has(i.id));
  const removed = before.filter((i) => !afterById.has(i.id));
  const changed = after.filter((i) => {
    const prev = beforeById.get(i.id);
    return prev && prev.quantity !== i.quantity;
  });

  const parts: string[] = [];
  if (added.length) parts.push(`added ${added.map((i) => i.itemName).join(', ')}`);
  if (removed.length) parts.push(`removed ${removed.map((i) => i.itemName).join(', ')}`);
  changed.forEach((i) => {
    const prev = beforeById.get(i.id)!;
    parts.push(`${i.itemName} ${prev.quantity} → ${i.quantity} ${i.uom}`);
  });
  return parts.length ? `${capitalise(parts.join('; '))}.` : 'Line details revised.';
}

// ===========================================================================
// 8. EXCEL IMPORT
// ===========================================================================
//
// Parsing is deliberately forgiving about column *names* — sheets come from
// whoever maintains them, so headers are matched case- and space-insensitively
// against a list of aliases — and deliberately strict about *values*: a PCTR row
// with no average roll weight cannot price an order, so it is rejected with its
// row number rather than imported half-broken.
//
// `xlsx` is loaded on demand. It is by far the largest dependency here and
// nobody needs it until they open the import screen, so it stays out of the
// main bundle.

export type ImportKind = 'products' | 'customers';

export interface RowIssue {
  /** 1-based row number as it appears in Excel, header included. */
  row: number;
  column: string;
  message: string;
}

export interface ParseResult<T> {
  kind: ImportKind;
  /** Rows that passed validation and are safe to commit. */
  valid: T[];
  issues: RowIssue[];
  /** Headers as they appeared in the sheet, for the mapping preview. */
  headers: string[];
  totalRows: number;
}

export interface CommitResult {
  created: number;
  updated: number;
}

const PRODUCT_ALIASES: Record<string, string[]> = {
  code: ['item code', 'code', 'item_code', 'sku', 'product code'],
  name: ['item name', 'name', 'description', 'product', 'product name'],
  category: ['category', 'type', 'product category', 'group'],
  size: ['size', 'dimension', 'dimensions'],
  // The sheets carry the same misnomer as ERPNext: an "avg weight per roll"
  // column holds the weight of one *belt*. See `Product.weightPerBelt`.
  weightPerBelt: ['avg weight per roll', 'average weight', 'avg roll weight', 'avg weight', 'average weight per roll', 'weight per belt', 'belt weight'],
  beltsPerRoll: ['belts per roll', 'belts/roll', 'no of belts', 'belts'],
  weightPerRoll: ['weight per roll', 'roll weight', 'exact weight per roll', 'exact weight', 'total roll weight'],
  tinSize: ['tin size', 'volume', 'litres', 'liters', 'size (l)'],
  defaultRate: ['rate', 'standard rate', 'default rate', 'price'],
  hsnCode: ['hsn', 'hsn code', 'hsn_code'],
};

const CUSTOMER_ALIASES: Record<string, string[]> = {
  id: ['customer id', 'code', 'customer code', 'id'],
  name: ['customer name', 'name', 'customer'],
  destination: ['destination', 'delivery location', 'location', 'place'],
  address: ['address', 'billing address', 'full address'],
  gstin: ['gstin', 'gst', 'gst no', 'gst number', 'gstin/uin'],
  state: ['state', 'state name'],
  phone: ['phone', 'mobile', 'contact', 'phone no'],
  email: ['email', 'email id', 'e-mail'],
  creditLimit: ['credit limit', 'limit'],
  assignedReps: ['reps', 'sales person', 'assigned reps', 'rep'],
};

const CATEGORY_SYNONYMS: Record<string, ProductCategory> = {
  pctr: 'PCTR',
  'precured tread rubber': 'PCTR',
  precured: 'PCTR',
  ctr: 'CTR',
  'conventional tread rubber': 'CTR',
  conventional: 'CTR',
  bg: 'BG',
  'bonding gum': 'BG',
  gum: 'BG',
  vs: 'VS',
  'vulcanizing solution': 'VS',
  'vulcanising solution': 'VS',
  solution: 'VS',
};

function normaliseHeader(header: string): string {
  return String(header).trim().toLowerCase().replace(/[\s_]+/g, ' ');
}

/** Build header→field lookup from the alias tables above. */
function buildHeaderMap(headers: string[], aliases: Record<string, string[]>): Map<string, string> {
  const map = new Map<string, string>();
  headers.forEach((h) => {
    const n = normaliseHeader(h);
    for (const [field, options] of Object.entries(aliases)) {
      if (options.includes(n)) {
        map.set(h, field);
        return;
      }
    }
  });
  return map;
}

async function readSheet(
  file: ArrayBuffer,
): Promise<{ rows: Record<string, unknown>[]; headers: string[] }> {
  const XLSX = await import('xlsx');
  const wb = XLSX.read(file, { type: 'array' });
  const sheet = wb.Sheets[wb.SheetNames[0]];
  if (!sheet) return { rows: [], headers: [] };
  const rows = XLSX.utils.sheet_to_json<Record<string, unknown>>(sheet, { defval: '' });
  const headerRow = XLSX.utils.sheet_to_json<string[]>(sheet, { header: 1 })[0] ?? [];
  return { rows, headers: headerRow.map(String).filter(Boolean) };
}

async function parseProducts(file: ArrayBuffer): Promise<ParseResult<Product>> {
  const { rows, headers } = await readSheet(file);
  const map = buildHeaderMap(headers, PRODUCT_ALIASES);
  const valid: Product[] = [];
  const issues: RowIssue[] = [];

  rows.forEach((raw, i) => {
    const rowNo = i + 2; // header is row 1
    const get = (field: string): unknown => {
      for (const [header, mapped] of map) if (mapped === field) return raw[header];
      return undefined;
    };
    const push = (column: string, message: string) => issues.push({ row: rowNo, column, message });

    const code = String(get('code') ?? '').trim();
    const name = String(get('name') ?? '').trim();
    const category = CATEGORY_SYNONYMS[normaliseHeader(String(get('category') ?? ''))];

    if (!code) push('Item Code', 'Missing item code.');
    if (!name) push('Item Name', 'Missing item name.');
    if (!category) {
      push('Category', `Unrecognised category "${get('category') ?? ''}" — expected PCTR, CTR, BG or VS.`);
      return;
    }

    const product: Product = {
      code,
      name: name || code,
      category,
      size: str(get('size')),
      defaultRate: numOrUndef(get('defaultRate')),
      hsnCode: str(get('hsnCode')),
      active: true,
    };

    // Each family needs the numbers its pricing maths depends on.
    switch (category) {
      case 'PCTR': {
        const w = normaliseWeights({
          weightPerBelt: numOrUndef(get('weightPerBelt')),
          beltsPerRoll: numOrUndef(get('beltsPerRoll')),
          weightPerRoll: numOrUndef(get('weightPerRoll')),
        });
        Object.assign(product, w);
        if (!w.beltsPerRoll) push('Belts Per Roll', 'PCTR needs the number of belts per roll.');
        if (!w.weightPerBelt) {
          push(
            'Avg Weight Per Roll',
            'PCTR needs the per-belt weight in kg — the "Avg Weight Per Roll" column holds the weight of one belt, not one roll.',
          );
        }
        break;
      }
      case 'CTR': {
        // A conventional roll yields no belts, so the misnamed column cannot
        // mean anything but the roll itself here.
        product.weightPerRoll =
          numOrUndef(get('weightPerRoll')) ?? numOrUndef(get('weightPerBelt'));
        if (!product.weightPerRoll) push('Weight Per Roll', 'CTR needs an exact roll weight in kg.');
        break;
      }
      case 'VS': {
        const tin = numOrUndef(get('tinSize'));
        if (tin !== 10 && tin !== 30) push('Tin Size', 'Vulcanizing Solution must be a 10L or 30L tin.');
        else product.tinSize = tin;
        break;
      }
      case 'BG':
        break;
    }

    if (!issues.some((x) => x.row === rowNo)) valid.push(product);
  });

  return { kind: 'products', valid, issues, headers, totalRows: rows.length };
}

async function parseCustomers(file: ArrayBuffer): Promise<ParseResult<Customer>> {
  const { rows, headers } = await readSheet(file);
  const map = buildHeaderMap(headers, CUSTOMER_ALIASES);
  const valid: Customer[] = [];
  const issues: RowIssue[] = [];

  rows.forEach((raw, i) => {
    const rowNo = i + 2;
    const get = (field: string): unknown => {
      for (const [header, mapped] of map) if (mapped === field) return raw[header];
      return undefined;
    };
    const push = (column: string, message: string) => issues.push({ row: rowNo, column, message });

    const name = String(get('name') ?? '').trim();
    const gstin = String(get('gstin') ?? '').trim().toUpperCase();
    const address = String(get('address') ?? '').trim();

    if (!name) push('Customer Name', 'Missing customer name.');
    // GST and address both print on the proforma, so a blank one is a real
    // problem rather than a cosmetic gap (1.3).
    if (!address) push('Address', 'Address is required — it prints on the proforma.');
    if (!gstin) push('GSTIN', 'GSTIN is required — it prints on the proforma.');
    else if (!/^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][0-9A-Z][Z][0-9A-Z]$/.test(gstin)) {
      push('GSTIN', `"${gstin}" is not a valid 15-character GSTIN.`);
    }

    if (issues.some((x) => x.row === rowNo)) return;

    valid.push({
      id: String(get('id') ?? '').trim() || name,
      name,
      destination: str(get('destination')) ?? address.split(',').slice(-2)[0]?.trim() ?? address,
      route: str(get('route')),
      address,
      gstin,
      state: str(get('state')) ?? '',
      phone: str(get('phone')),
      email: str(get('email')),
      outstandingBalance: 0,
      creditLimit: numOrUndef(get('creditLimit')) ?? 0,
      assignedReps: String(get('assignedReps') ?? '')
        .split(/[,|]/)
        .map((s) => s.trim())
        .filter(Boolean),
    });
  });

  return { kind: 'customers', valid, issues, headers, totalRows: rows.length };
}

async function commitProducts(products: Product[]): Promise<CommitResult> {
  if (USE_MOCK) {
    return mutate((d) => {
      let created = 0;
      let updated = 0;
      products.forEach((p) => {
        const i = d.products.findIndex((x) => x.code === p.code);
        if (i >= 0) {
          d.products[i] = { ...d.products[i], ...p };
          updated += 1;
        } else {
          d.products.push(p);
          created += 1;
        }
      });
      return { created, updated };
    });
  }

  let created = 0;
  for (const p of products) {
    const body: Record<string, unknown> = {
      item_code: p.code,
      item_name: p.name,
      stock_uom: p.category === 'VS' ? 'Litre' : 'Kg',
      standard_rate: p.defaultRate ?? 0,
      gst_hsn_code: p.hsnCode,
      // Back into the Item master's own vocabulary. `custom_product_category`
      // is a Select there and rejects `PCTR`/`CTR`/`BG`/`VS` outright.
      [ITEM_FIELD.category]: LINE_CATEGORY_TO_ITEM[p.category],
      // Written back under ERPNext's names, misnomer and all: the site keeps
      // the per-belt figure in `custom_avg_weight_per_roll`, and writing a roll
      // weight there would corrupt the master for every other reader.
      [ITEM_FIELD.weightPerBelt]: p.weightPerBelt,
      [ITEM_FIELD.beltsPerRoll]: p.beltsPerRoll,
      [ITEM_FIELD.weightPerRoll]: p.weightPerRoll,
      [ITEM_FIELD.packLitres]: p.tinSize,
    };
    // Upsert: try an update, fall back to create when the item is new.
    try {
      await updateDoc(DOCTYPE.item, p.code, body);
    } catch {
      await createDoc(DOCTYPE.item, body);
      created += 1;
    }
  }
  return { created, updated: products.length - created };
}

async function commitCustomers(customers: Customer[]): Promise<CommitResult> {
  if (USE_MOCK) {
    return mutate((d) => {
      let created = 0;
      let updated = 0;
      customers.forEach((c) => {
        const i = d.customers.findIndex((x) => x.id === c.id || x.name === c.name);
        if (i >= 0) {
          // Keep the live outstanding balance; the sheet does not own it.
          d.customers[i] = {
            ...d.customers[i],
            ...c,
            outstandingBalance: d.customers[i].outstandingBalance,
          };
          updated += 1;
        } else {
          d.customers.push(c);
          created += 1;
        }
      });
      return { created, updated };
    });
  }

  let created = 0;
  for (const c of customers) {
    const body: Record<string, unknown> = {
      customer_name: c.name,
      primary_address: c.address,
      mobile_no: c.phone,
      email_id: c.email,
      [CUSTOMER_FIELD.gstin]: c.gstin,
      [CUSTOMER_FIELD.destination]: c.destination,
      [CUSTOMER_FIELD.creditLimit]: c.creditLimit,
      [CUSTOMER_FIELD.assignedReps]: c.assignedReps.length ? `|${c.assignedReps.join('|')}|` : '',
    };
    try {
      await updateDoc(DOCTYPE.customer, c.id, body);
    } catch {
      await createDoc(DOCTYPE.customer, body);
      created += 1;
    }
  }
  return { created, updated: customers.length - created };
}

/** A blank sheet with the expected headers, so the office can fill it in. */
async function downloadTemplate(kind: ImportKind): Promise<void> {
  const XLSX = await import('xlsx');
  const headers =
    kind === 'products'
      ? ['Item Code', 'Item Name', 'Category', 'Size', 'Avg Weight Per Roll', 'Belts Per Roll', 'Exact Weight Per Roll', 'Tin Size', 'Rate', 'HSN Code']
      : ['Customer ID', 'Customer Name', 'Destination', 'Address', 'GSTIN', 'State', 'Phone', 'Email', 'Credit Limit', 'Reps'];

  const example =
    kind === 'products'
      ? [
          ['PCTR-140-08', 'Precured Tread 140mm x 8mm', 'PCTR', '140 x 8', 28.5, 6, '', '', 262, '40061000'],
          ['CTR-10-450', 'Conventional Tread 10mm x 450mm', 'CTR', '10 x 450', '', '', 40, '', 240, '40061000'],
          ['BG-STD', 'Bonding Gum — Standard', 'BG', '', '', '', '', '', 185, '40059100'],
          ['VS-10L', 'Vulcanizing Solution 10L', 'VS', '', '', '', '', 10, 1450, '40059900'],
        ]
      : [['CUST-0001', 'Kerala Tyre Retreaders', 'Aluva, Ernakulam', 'Door 14/221, NH Bypass, Aluva 683101', '32AABCK1234M1Z5', 'Kerala', '9847011223', '', 500000, 'Subhash']];

  const ws = XLSX.utils.aoa_to_sheet([headers, ...example]);
  const wb = XLSX.utils.book_new();
  XLSX.utils.book_append_sheet(wb, ws, kind === 'products' ? 'Products' : 'Customers');
  XLSX.writeFile(wb, `manna-${kind}-template.xlsx`);
}

// ===========================================================================
// SHARED UTILITIES
// ===========================================================================

function str(v: unknown): string | undefined {
  const s = String(v ?? '').trim();
  return s === '' ? undefined : s;
}

function numOrUndef(v: unknown): number | undefined {
  if (v === '' || v == null) return undefined;
  const n = Number(v);
  return Number.isFinite(n) && n !== 0 ? n : undefined;
}

function round3(n: number): number {
  return Math.round(n * 1000) / 1000;
}

function capitalise(s: string): string {
  return s.charAt(0).toUpperCase() + s.slice(1);
}

function formatMoney(n: number): string {
  return `₹${n.toLocaleString('en-IN', { maximumFractionDigits: 2 })}`;
}

// ===========================================================================
// 9. HR
// ===========================================================================

/**
 * People, attendance and leave.
 *
 * These three map onto stock ERPNext HR doctypes rather than custom ones, so
 * the real branch is mostly field renaming: `Employee`, `Attendance` and
 * `Leave Application` already exist on any site with the HR app installed.
 * Where ERPNext spells a status `On Leave` and we spell it `on_leave`, the
 * translation happens here and nowhere else.
 */

// ===========================================================================
// FIELD ATTENDANCE — the real HR doctypes on this site
// ===========================================================================
//
// `Sales Person` + `Attendance Log` + `Leave Request` + `Attendance
// Regularization`. See `domain/attendance.ts` for why these and not the
// Frappe HR ones, which are not installed.
//
// Read-only for now. Approvals live in the PWA rather than here because a
// decision has to be attributable to the signed-in user, and this module is
// the only place that knows who that is.

async function listSalesPeople(): Promise<SalesPerson[]> {
  const rows = await listDocs<Record<string, unknown>>(DOCTYPE.salesPerson, {
    fields: ['name', ...Object.values(SALES_PERSON_FIELD)],
    orderBy: `${SALES_PERSON_FIELD.personName} asc`,
    limit: 0,
  }).catch(ifMissing<Record<string, unknown>[]>([], DOCTYPE.salesPerson));

  return rows.map((r) => ({
    id: String(r.name),
    name: str(r[SALES_PERSON_FIELD.personName]) ?? String(r.name),
    teamManager: str(r[SALES_PERSON_FIELD.teamManager]) ?? '',
    unit: str(r[SALES_PERSON_FIELD.unit]) ?? '',
    userId: str(r[SALES_PERSON_FIELD.user]),
    enabled: Number(r[SALES_PERSON_FIELD.enabled]) === 1,
    isGroup: Number(r[SALES_PERSON_FIELD.isGroup]) === 1,
  }));
}

/** Punch records from `fromIso` onward. The calendar needs months, not days. */
async function listAttendanceLogs(fromIso: string): Promise<AttendanceLog[]> {
  const rows = await listDocs<Record<string, unknown>>(DOCTYPE.attendanceLog, {
    fields: ['name', ...Object.values(ATTENDANCE_LOG_FIELD)],
    filters: [[ATTENDANCE_LOG_FIELD.date, '>=', fromIso]],
    orderBy: `${ATTENDANCE_LOG_FIELD.date} desc`,
    limit: 0,
  }).catch(ifMissing<Record<string, unknown>[]>([], DOCTYPE.attendanceLog));

  return rows.map((r) => ({
    id: String(r.name),
    person: str(r[ATTENDANCE_LOG_FIELD.person]) ?? '',
    date: (str(r[ATTENDANCE_LOG_FIELD.date]) ?? '').slice(0, 10),
    punchIn: str(r[ATTENDANCE_LOG_FIELD.punchIn]),
    punchOut: str(r[ATTENDANCE_LOG_FIELD.punchOut]),
    status: (str(r[ATTENDANCE_LOG_FIELD.status]) as AttendanceLog['status']) ?? 'Punched In',
    workingHours: Number(r[ATTENDANCE_LOG_FIELD.workingHours]) || 0,
    remarks: str(r[ATTENDANCE_LOG_FIELD.remarks]),
  }));
}

async function listLeaveRequestsLive(): Promise<FieldLeaveRequest[]> {
  const rows = await listDocs<Record<string, unknown>>(DOCTYPE.leaveRequest, {
    fields: ['name', ...Object.values(LEAVE_REQUEST_FIELD)],
    orderBy: `${LEAVE_REQUEST_FIELD.date} desc`,
    limit: 0,
  }).catch(ifMissing<Record<string, unknown>[]>([], DOCTYPE.leaveRequest));

  return rows.map(toFieldLeaveRequest);
}

function toFieldLeaveRequest(r: Record<string, unknown>): FieldLeaveRequest {
  return ({
    id: String(r.name),
    person: str(r[LEAVE_REQUEST_FIELD.person]) ?? '',
    date: (str(r[LEAVE_REQUEST_FIELD.date]) ?? '').slice(0, 10),
    days: Number(r[LEAVE_REQUEST_FIELD.days]) || 1,
    halfDay: Number(r[LEAVE_REQUEST_FIELD.halfDay]) === 1,
    halfDayPeriod: str(r[LEAVE_REQUEST_FIELD.halfDayPeriod]) as FieldLeaveRequest['halfDayPeriod'],
    reason: str(r[LEAVE_REQUEST_FIELD.reason]),
    status: (str(r[LEAVE_REQUEST_FIELD.status]) as FieldLeaveRequest['status']) ?? 'Pending Approval',
    approverType:
      (str(r[LEAVE_REQUEST_FIELD.approverType]) as FieldLeaveRequest['approverType']) ?? 'Sales Manager',
    teamManager: str(r[LEAVE_REQUEST_FIELD.teamManager]),
    requesterIsManager: Number(r[LEAVE_REQUEST_FIELD.requesterIsManager]) === 1,
    decidedBy: str(r[LEAVE_REQUEST_FIELD.decidedBy]),
    managerApproved: Number(r[LEAVE_REQUEST_FIELD.managerApproved]) === 1,
    managerApprovedBy: str(r[LEAVE_REQUEST_FIELD.managerApprovedBy]),
    hrApproved: Number(r[LEAVE_REQUEST_FIELD.hrApproved]) === 1,
    hrApprovedBy: str(r[LEAVE_REQUEST_FIELD.hrApprovedBy]),
  });
}

/**
 * Record one party's decision on a leave request.
 *
 * The two approvals are independent, so this only ever writes the caller's own
 * flag. `status` is promoted to `Approved` solely when BOTH are set — the read
 * is done first so the other party's flag is the current one, not whatever the
 * screen last saw.
 *
 * A rejection is final from either side and does not wait for the other.
 */
async function decideLeaveRequest(input: {
  id: string;
  as: 'hr' | 'manager';
  approve: boolean;
  by: string;
}): Promise<FieldLeaveRequest> {
  const doc = await getDoc<Record<string, unknown>>(DOCTYPE.leaveRequest, input.id);

  if (!input.approve) {
    const rejected = await updateDoc<Record<string, unknown>>(DOCTYPE.leaveRequest, input.id, {
      [LEAVE_REQUEST_FIELD.status]: 'Rejected',
      [LEAVE_REQUEST_FIELD.decidedBy]: input.by,
    });
    return toFieldLeaveRequest(rejected);
  }

  /*
   * The other party's approval may have been made outside this dashboard, in
   * which case only `status`/`approver_type` record it — see
   * `managerHasApproved` in `domain/approvals`. Reading the raw flag alone
   * would drop an approval that already exists and re-open a granted leave.
   */
  const legacyApproved = str(doc[LEAVE_REQUEST_FIELD.status]) === 'Approved';
  const approverType = str(doc[LEAVE_REQUEST_FIELD.approverType]);
  const managerApproved =
    input.as === 'manager'
      ? true
      : Number(doc[LEAVE_REQUEST_FIELD.managerApproved]) === 1 ||
        (legacyApproved && approverType === 'Sales Manager');
  const hrApproved =
    input.as === 'hr'
      ? true
      : Number(doc[LEAVE_REQUEST_FIELD.hrApproved]) === 1 ||
        (legacyApproved && approverType === 'HR');

  // A manager's own leave needs HR alone — there is no second signature to
  // wait for, and requiring one would leave it permanently ungranted.
  const requesterIsManager = Number(doc[LEAVE_REQUEST_FIELD.requesterIsManager]) === 1;
  const complete = requesterIsManager ? hrApproved : managerApproved && hrApproved;

  const patch: Record<string, unknown> = {
    [LEAVE_REQUEST_FIELD.managerApproved]: managerApproved ? 1 : 0,
    [LEAVE_REQUEST_FIELD.hrApproved]: hrApproved ? 1 : 0,
    [LEAVE_REQUEST_FIELD.status]: complete ? 'Approved' : 'Pending Approval',
  };
  if (input.as === 'manager') patch[LEAVE_REQUEST_FIELD.managerApprovedBy] = input.by;
  if (input.as === 'hr') patch[LEAVE_REQUEST_FIELD.hrApprovedBy] = input.by;
  if (complete) patch[LEAVE_REQUEST_FIELD.decidedBy] = input.by;

  const saved = await updateDoc<Record<string, unknown>>(DOCTYPE.leaveRequest, input.id, patch);
  return toFieldLeaveRequest(saved);
}

/**
 * Take back this party's decision on a leave request.
 *
 * Clears only the caller's own flag — the other party's approval is theirs to
 * withdraw, not ours — and drops the request back to pending, since it is by
 * definition no longer fully approved. A revoked rejection returns to pending
 * too, so it can be decided again rather than staying dead.
 */
async function revokeLeaveDecision(input: {
  id: string;
  as: 'hr' | 'manager';
}): Promise<FieldLeaveRequest> {
  const patch: Record<string, unknown> = {
    [LEAVE_REQUEST_FIELD.status]: 'Pending Approval',
    [LEAVE_REQUEST_FIELD.decidedBy]: '',
  };
  if (input.as === 'manager') {
    patch[LEAVE_REQUEST_FIELD.managerApproved] = 0;
    patch[LEAVE_REQUEST_FIELD.managerApprovedBy] = '';
  } else {
    patch[LEAVE_REQUEST_FIELD.hrApproved] = 0;
    patch[LEAVE_REQUEST_FIELD.hrApprovedBy] = '';
  }
  const saved = await updateDoc<Record<string, unknown>>(DOCTYPE.leaveRequest, input.id, patch);
  return toFieldLeaveRequest(saved);
}

/**
 * Take back a regularization decision.
 *
 * `completion_status` is deliberately left alone: if the attendance log was
 * already rewritten, un-approving does not un-rewrite it, and silently
 * clearing the flag would hide that the log and the request now disagree.
 */
async function revokeRegularization(input: {
  id: string;
  by: string;
  remarks?: string;
}): Promise<AttendanceRegularization> {
  const saved = await updateDoc<Record<string, unknown>>(
    DOCTYPE.attendanceRegularization,
    input.id,
    {
      [REGULARIZATION_FIELD.status]: 'Pending Approval',
      [REGULARIZATION_FIELD.decidedBy]: '',
      [REGULARIZATION_FIELD.decisionRemarks]:
        input.remarks ?? `Decision revoked by ${input.by}`,
    },
  );
  return toRegularization(saved);
}

/** Whole hours between two Frappe timestamps, to 2dp. Never negative. */
function hoursBetween(from?: string, to?: string): number {
  if (!from || !to) return 0;
  const a = new Date(from.replace(' ', 'T')).getTime();
  const b = new Date(to.replace(' ', 'T')).getTime();
  if (Number.isNaN(a) || Number.isNaN(b) || b <= a) return 0;
  return Math.round(((b - a) / 3_600_000) * 100) / 100;
}

/** "2026-08-05" + "09:30" -> "2026-08-05 09:30:00". */
export function stampFor(dateIso: string, hhmm: string): string {
  return `${dateIso} ${hhmm.length === 5 ? `${hhmm}:00` : hhmm}`;
}

export interface AttendanceEdit {
  person: string;
  date: string;
  /** Full timestamps. Omit both to leave the day with no punches. */
  punchIn?: string;
  punchOut?: string;
  remarks?: string;
}

/**
 * Write one person's attendance for one day, creating the record if needed.
 *
 * `working_hours` is always recomputed here rather than trusted from the
 * caller: it is what payroll multiplies, and letting a screen supply it would
 * make two places responsible for the same number. A day with a punch-in and
 * no punch-out stays `Punched In` with zero hours — an open shift is a real
 * state, not a zero-length one.
 */
async function upsertAttendanceLog(edit: AttendanceEdit): Promise<AttendanceLog> {
  const existing = await listDocs<{ name: string }>(DOCTYPE.attendanceLog, {
    fields: ['name'],
    filters: [
      [ATTENDANCE_LOG_FIELD.person, '=', edit.person],
      [ATTENDANCE_LOG_FIELD.date, '=', edit.date],
    ],
    limit: 1,
  }).catch(() => []);

  const closed = Boolean(edit.punchIn && edit.punchOut);
  const body: Record<string, unknown> = {
    [ATTENDANCE_LOG_FIELD.person]: edit.person,
    [ATTENDANCE_LOG_FIELD.date]: edit.date,
    [ATTENDANCE_LOG_FIELD.punchIn]: edit.punchIn ?? null,
    [ATTENDANCE_LOG_FIELD.punchOut]: edit.punchOut ?? null,
    [ATTENDANCE_LOG_FIELD.status]: closed ? 'Punched Out' : 'Punched In',
    [ATTENDANCE_LOG_FIELD.workingHours]: hoursBetween(edit.punchIn, edit.punchOut),
  };
  if (edit.remarks != null) body[ATTENDANCE_LOG_FIELD.remarks] = edit.remarks;

  const saved = existing.length
    ? await updateDoc<Record<string, unknown>>(DOCTYPE.attendanceLog, existing[0]!.name, body)
    : await createDoc<Record<string, unknown>>(DOCTYPE.attendanceLog, body);

  return toAttendanceLog(saved);
}

function toAttendanceLog(r: Record<string, unknown>): AttendanceLog {
  return {
    id: String(r.name),
    person: str(r[ATTENDANCE_LOG_FIELD.person]) ?? '',
    date: (str(r[ATTENDANCE_LOG_FIELD.date]) ?? '').slice(0, 10),
    punchIn: str(r[ATTENDANCE_LOG_FIELD.punchIn]),
    punchOut: str(r[ATTENDANCE_LOG_FIELD.punchOut]),
    status: (str(r[ATTENDANCE_LOG_FIELD.status]) as AttendanceLog['status']) ?? 'Punched In',
    workingHours: Number(r[ATTENDANCE_LOG_FIELD.workingHours]) || 0,
    remarks: str(r[ATTENDANCE_LOG_FIELD.remarks]),
  };
}

/**
 * Write an approved regularization into the attendance log.
 *
 * This is the step that used to be done by hand, and the reason twelve
 * approved corrections are sitting with the hours never moved. The remark
 * follows the wording already in the data so a rewritten day is recognisable
 * either from here or from Desk.
 *
 * `completion_status` is set only after the log write succeeds. If it fails,
 * the regularization stays `Approved` / `Not Completed` — which is exactly the
 * state the dashboard already surfaces, so a failure is visible rather than
 * silently swallowed.
 */
async function applyRegularization(input: {
  id: string;
  person: string;
  date: string;
  punchIn?: string;
  punchOut?: string;
}): Promise<{ created: boolean }> {
  const existing = await listDocs<{ name: string }>(DOCTYPE.attendanceLog, {
    fields: ['name'],
    filters: [
      [ATTENDANCE_LOG_FIELD.person, '=', input.person],
      [ATTENDANCE_LOG_FIELD.date, '=', input.date],
    ],
    limit: 1,
  }).catch(() => []);

  const created = existing.length === 0;
  await upsertAttendanceLog({
    person: input.person,
    date: input.date,
    punchIn: input.punchIn,
    punchOut: input.punchOut,
    remarks: created
      ? `Created per ${input.id} (approved) - no punch was recorded on this date`
      : `Regularized as per ${input.id} (approved)`,
  });

  await updateDoc(DOCTYPE.attendanceRegularization, input.id, {
    [REGULARIZATION_FIELD.completionStatus]: 'Completed',
  });

  return { created };
}

/** Decide a regularization. Routing lives in `domain/approvals`. */
async function decideRegularization(input: {
  id: string;
  approve: boolean;
  by: string;
  remarks?: string;
  /** Skip the attendance write — for the rare correction-only decision. */
  applyToLog?: boolean;
}): Promise<AttendanceRegularization> {
  const saved = await updateDoc<Record<string, unknown>>(
    DOCTYPE.attendanceRegularization,
    input.id,
    {
      [REGULARIZATION_FIELD.status]: input.approve ? 'Approved' : 'Rejected',
      [REGULARIZATION_FIELD.decidedBy]: input.by,
      ...(input.remarks ? { [REGULARIZATION_FIELD.decisionRemarks]: input.remarks } : {}),
    },
  );
  const ar = toRegularization(saved);

  /*
   * Approving and applying are one event now. They were two, and that is why
   * twelve approved corrections sat with the hours never moved — a manual
   * second step is a step that gets forgotten.
   */
  if (input.approve && input.applyToLog !== false) {
    await applyRegularization({
      id: ar.id,
      person: ar.person,
      date: ar.date,
      punchIn: ar.requestedPunchIn,
      punchOut: ar.requestedPunchOut,
    });
    return { ...ar, completionStatus: 'Completed' };
  }
  return ar;
}

async function listRegularizations(): Promise<AttendanceRegularization[]> {
  const rows = await listDocs<Record<string, unknown>>(DOCTYPE.attendanceRegularization, {
    fields: ['name', ...Object.values(REGULARIZATION_FIELD)],
    orderBy: 'creation desc',
    limit: 0,
  }).catch(ifMissing<Record<string, unknown>[]>([], DOCTYPE.attendanceRegularization));

  return rows.map(toRegularization);
}

function toRegularization(r: Record<string, unknown>): AttendanceRegularization {
  return ({
    id: String(r.name),
    person: str(r[REGULARIZATION_FIELD.person]) ?? '',
    date: (str(r[REGULARIZATION_FIELD.date]) ?? '').slice(0, 10),
    requestedPunchIn: str(r[REGULARIZATION_FIELD.requestedPunchIn]),
    requestedPunchOut: str(r[REGULARIZATION_FIELD.requestedPunchOut]),
    reason: str(r[REGULARIZATION_FIELD.reason]),
    status:
      (str(r[REGULARIZATION_FIELD.status]) as AttendanceRegularization['status']) ??
      'Pending Approval',
    approverType:
      (str(r[REGULARIZATION_FIELD.approverType]) as AttendanceRegularization['approverType']) ??
      'Sales Manager',
    teamManager: str(r[REGULARIZATION_FIELD.teamManager]),
    requesterIsManager: Number(r[REGULARIZATION_FIELD.requesterIsManager]) === 1,
    decidedBy: str(r[REGULARIZATION_FIELD.decidedBy]),
    decisionRemarks: str(r[REGULARIZATION_FIELD.decisionRemarks]),
    // An empty completion field means nobody has applied it, which is the
    // same operational state as an explicit "Not Completed".
    completionStatus:
      str(r[REGULARIZATION_FIELD.completionStatus]) === 'Completed' ? 'Completed' : 'Not Completed',
  });
}

// ===========================================================================
// CUSTOMERS AND TEAM ORDERS
// ===========================================================================

/**
 * Every customer, or only those assigned to the given reps.
 *
 * `custom_assigned_reps` is a Link field holding a bare Sales Person name, so
 * the filter is an `in` on exact names. It was once pipe-wrapped free text
 * matched with LIKE; that changed, and a LIKE here silently returns nothing.
 */
/**
 * Rows a manager may see, merged from the named owners' rows plus, when
 * `reps` carries the `''` sentinel (from `visibleOwnerValues`, a pooled
 * unit), whatever nobody has claimed yet.
 *
 * Two queries, not one: Frappe stores an omitted Link/Data field as SQL
 * `NULL`, not `''` — verified live on 18 Aug 2026 by inserting a Customer
 * with the field untouched and reading it back. `field IN (...)` can never
 * match `NULL`, in any SQL, whatever is in the list — there is no way to
 * fold "unassigned" into a single `in` filter. `is not set` is what
 * actually catches it, and empty string too, which Frappe treats the same
 * way there. The `''` sentinel itself is never sent to Frappe.
 */
async function visibleDocs(
  doctype: string,
  field: string,
  /**
   * The caller's own unit. Its territory root is what scopes an unowned row
   * to a unit; a unit with no configured root does not widen at all.
   */
  unit: string | undefined,
  reps: string[] | undefined,
  fields: string[],
  orderBy: string,
): Promise<Record<string, unknown>[]> {
  const fetch = (filters: Filter[]) =>
    listDocs<Record<string, unknown>>(doctype, { fields, filters, orderBy, limit: 0 }).catch(
      ifMissing<Record<string, unknown>[]>([], doctype),
    );

  if (!reps || !reps.length) return fetch([]);

  const includeUnassigned = reps.includes('');
  const named = reps.filter((r) => r !== '');
  const owned = named.length ? await fetch([[field, 'in', named]]) : [];
  if (!includeUnassigned) return owned;

  /*
   * Scoped by territory, and that scoping is the point.
   *
   * Unscoped, `is not set` answers with every unowned record in the company,
   * so a UAE login was shown India's unassigned customers and leads — the
   * cross-unit leak `visibleReps` exists to prevent, walked straight around
   * by the widening meant to help.
   *
   * Territory rather than route, because the UAE parties were imported with
   * no rep *and* no route: the territory is the only thing on such a record
   * that says which side of the business it belongs to.
   */
  const root = unit ? UNIT_TERRITORY_ROOT[unit] : undefined;
  if (!root) return owned;
  const territories = await listTerritorySubtree(root);
  if (!territories.length) return owned;

  const unclaimed = await fetch([
    [field, 'is', 'not set'],
    [VISIBILITY_FIELD.territory, 'in', territories],
  ]);
  const seen = new Set(owned.map((r) => String(r.name)));
  return [...owned, ...unclaimed.filter((r) => !seen.has(String(r.name)))];
}

/** A territory and everything under it. Empty on failure — never "all". */
async function listTerritorySubtree(root: string): Promise<string[]> {
  const rows = await listDocs<Record<string, unknown>>(DOCTYPE.territory, {
    fields: ['name', 'parent_territory'],
    limit: 0,
  }).catch(ifMissing<Record<string, unknown>[]>([], DOCTYPE.territory));
  return territorySubtree(
    rows.map((r) => ({ name: String(r.name), parent: str(r.parent_territory) })),
    root,
  );
}

async function listSalesCustomers(reps?: string[], unit?: string): Promise<SalesCustomer[]> {
  const rows = await visibleDocs(
    DOCTYPE.customer,
    SALES_CUSTOMER_FIELD.assignedRep,
    unit,
    reps,
    ['name', ...Object.values(SALES_CUSTOMER_FIELD)],
    `${SALES_CUSTOMER_FIELD.customerName} asc`,
  );

  return rows.map((r) => ({
    id: String(r.name),
    name: str(r[SALES_CUSTOMER_FIELD.customerName]) ?? String(r.name),
    assignedRep: str(r[SALES_CUSTOMER_FIELD.assignedRep]),
    route: str(r[SALES_CUSTOMER_FIELD.route]),
    gstin: str(r[SALES_CUSTOMER_FIELD.gstin]),
    creditLimit: Number(r[SALES_CUSTOMER_FIELD.creditLimit]) || 0,
    outstanding: Number(r[SALES_CUSTOMER_FIELD.outstanding]) || 0,
    outstanding0_30: Number(r[SALES_CUSTOMER_FIELD.outstanding0_30]) || 0,
    outstanding30_60: Number(r[SALES_CUSTOMER_FIELD.outstanding30_60]) || 0,
    outstanding60_90: Number(r[SALES_CUSTOMER_FIELD.outstanding60_90]) || 0,
    outstanding90Plus: Number(r[SALES_CUSTOMER_FIELD.outstanding90Plus]) || 0,
    overduePastTerms: Number(r[SALES_CUSTOMER_FIELD.overduePastTerms]) || 0,
    paymentTerms: str(r[SALES_CUSTOMER_FIELD.paymentTerms]),
    overdueDays: Number(r[SALES_CUSTOMER_FIELD.overdueDays]) || 0,
    locationStatus: str(r[SALES_CUSTOMER_FIELD.locationStatus]) as SalesCustomer['locationStatus'],
    latitude: Number(r[SALES_CUSTOMER_FIELD.latitude]) || 0,
    longitude: Number(r[SALES_CUSTOMER_FIELD.longitude]) || 0,
    capturedBy: str(r[SALES_CUSTOMER_FIELD.capturedBy]),
    bannerPhoto: str(r[SALES_CUSTOMER_FIELD.bannerPhoto]),
  }));
}

/** Leads, optionally narrowed to a set of reps. */
async function listLeads(reps?: string[], unit?: string): Promise<SalesLead[]> {
  const rows = await visibleDocs(
    DOCTYPE.lead,
    LEAD_FIELD.rep,
    unit,
    reps,
    ['name', ...Object.values(LEAD_FIELD)],
    'modified desc',
  );

  return rows.map((r) => ({
    id: String(r.name),
    name: str(r[LEAD_FIELD.leadName]) ?? str(r[LEAD_FIELD.companyName]) ?? String(r.name),
    companyName: str(r[LEAD_FIELD.companyName]),
    rep: str(r[LEAD_FIELD.rep]),
    route: str(r[LEAD_FIELD.route]),
    gstin: str(r[LEAD_FIELD.gstin]),
    address: str(r[LEAD_FIELD.address]),
    city: str(r[LEAD_FIELD.city]),
    mobile: str(r[LEAD_FIELD.mobile]),
    shopType: str(r[LEAD_FIELD.shopType]),
    status: str(r[LEAD_FIELD.status]),
    customer: str(r[LEAD_FIELD.customer]),
    locationStatus: str(r[LEAD_FIELD.locationStatus]) as SalesLead['locationStatus'],
    capturedBy: str(r[LEAD_FIELD.capturedBy]),
    latitude: Number(r[LEAD_FIELD.latitude]) || 0,
    longitude: Number(r[LEAD_FIELD.longitude]) || 0,
    bannerPhoto: str(r[LEAD_FIELD.bannerPhoto]),
  }));
}

/**
 * Routes belonging to one rep.
 *
 * Routes are named `<Rep> - <Place>` and owned by a rep, so a customer of
 * Prashanth's can only sensibly be put on one of Prashanth's runs. Offering
 * the whole list of 98 would invite exactly the wrong choice.
 */
async function listRoutesFor(rep?: string): Promise<SalesRoute[]> {
  const filters: Filter[] = [[SALES_ROUTE_FIELD.isActive, '=', 1]];
  if (rep) filters.push([SALES_ROUTE_FIELD.rep, '=', rep]);

  const rows = await listDocs<Record<string, unknown>>(DOCTYPE.salesRoute, {
    fields: ['name', ...Object.values(SALES_ROUTE_FIELD)],
    filters,
    orderBy: `${SALES_ROUTE_FIELD.routeName} asc`,
    limit: 0,
  }).catch(ifMissing<Record<string, unknown>[]>([], DOCTYPE.salesRoute));

  return rows.map((r) => ({
    id: String(r.name),
    name: str(r[SALES_ROUTE_FIELD.routeName]) ?? String(r.name),
    rep: str(r[SALES_ROUTE_FIELD.rep]),
    isActive: Number(r[SALES_ROUTE_FIELD.isActive]) === 1,
  }));
}

/** Put a customer or a lead on a route. */
async function assignRoute(input: {
  kind: 'customer' | 'lead';
  id: string;
  route: string;
}): Promise<void> {
  const doctype = input.kind === 'customer' ? DOCTYPE.customer : DOCTYPE.lead;
  const field = input.kind === 'customer' ? SALES_CUSTOMER_FIELD.route : LEAD_FIELD.route;
  await updateDoc(doctype, input.id, { [field]: input.route });
}

/**
 * Sets who a customer or lead belongs to. UAE only (see `domain/visibility.ts`,
 * `canAssignOwner`) — callers must check that first; this does not re-check
 * it. Any pool member may assign any pool member, including themselves,
 * which is what lets a freshly imported, unowned record be claimed by
 * whoever gets to it first.
 */
async function assignOwner(input: {
  kind: 'customer' | 'lead';
  id: string;
  rep: string;
}): Promise<void> {
  const doctype = input.kind === 'customer' ? DOCTYPE.customer : DOCTYPE.lead;
  const field = input.kind === 'customer' ? SALES_CUSTOMER_FIELD.assignedRep : LEAD_FIELD.rep;
  await updateDoc(doctype, input.id, { [field]: input.rep });
}

/**
 * Decide a captured location.
 *
 * Approving copies the captured coordinates into the **verified** fields —
 * those are what the 2 km punch-in check runs against, so a location that is
 * approved but not copied verifies nobody. Rejecting returns it to
 * `Not Captured` so the rep is asked to capture it again, rather than leaving
 * a rejected reading that looks like a location.
 */
async function decideLocation(input: {
  kind: 'customer' | 'lead' | 'site';
  id: string;
  approve: boolean;
  latitude: number;
  longitude: number;
}): Promise<void> {
  /*
   * The three do NOT share field names. Customer and Lead are standard
   * doctypes carrying `custom_`-prefixed additions; `Customer Site` is a
   * custom doctype of our own and its fields are named plainly. Writing the
   * prefixed names to a site wrote fields that do not exist — the approval
   * landed nowhere, the phone never saw the site as verified, and it stayed
   * in the queue for ever.
   */
  const doctype =
    input.kind === 'customer'
      ? DOCTYPE.customer
      : input.kind === 'lead'
        ? DOCTYPE.lead
        : DOCTYPE.customerSite;
  const f =
    input.kind === 'customer'
      ? SALES_CUSTOMER_FIELD
      : input.kind === 'lead'
        ? LEAD_FIELD
        : CUSTOMER_SITE_FIELD;

  const body: Record<string, unknown> = input.approve
    ? {
        [f.locationStatus]: 'Verified',
        [f.verifiedLatitude]: input.latitude,
        [f.verifiedLongitude]: input.longitude,
      }
    : { [f.locationStatus]: 'Not Captured' };

  await updateDoc(doctype, input.id, body);
}

/** Everything waiting on a location decision, customers and leads together. */
async function listLocationQueue(reps?: string[]): Promise<LocationCheck[]> {
  const [customers, leads, sites] = await Promise.all([
    listSalesCustomers(reps),
    listLeads(reps),
    /*
     * `Customer Site` has no rows yet and only one custom field is declared on
     * it, so its remaining field names are unverified. Read with `*` rather
     * than a named list: an unknown field answers 417 and would take the whole
     * queue down with it, losing the customers and leads too.
     */
    listDocs<Record<string, unknown>>(DOCTYPE.customerSite, { fields: ['*'], limit: 0 }).catch(
      () => [] as Record<string, unknown>[],
    ),
  ]);

  const out: LocationCheck[] = [];
  for (const c of customers) {
    if (c.locationStatus !== 'Pending Verification') continue;
    out.push({
      kind: 'customer',
      id: c.id,
      name: c.name,
      rep: c.assignedRep,
      route: c.route,
      capturedBy: c.capturedBy,
      latitude: c.latitude,
      longitude: c.longitude,
      bannerPhoto: c.bannerPhoto,
      gstin: c.gstin,
    });
  }
  for (const l of leads) {
    if (l.locationStatus !== 'Pending Verification') continue;
    out.push({
      kind: 'lead',
      id: l.id,
      name: l.name,
      /*
       * Only when it differs from the name. On the live master they are
       * usually identical — "Janatha Tyres" in both — and printing the same
       * words twice on a card teaches the reader to skip the line.
       */
      companyName: l.companyName && l.companyName !== l.name ? l.companyName : undefined,
      rep: l.rep,
      route: l.route,
      capturedBy: l.capturedBy,
      latitude: l.latitude,
      longitude: l.longitude,
      bannerPhoto: l.bannerPhoto,
      address: l.address,
      city: l.city,
      mobile: l.mobile,
      shopType: l.shopType,
      gstin: l.gstin,
      status: l.status,
    });
  }

  /*
   * Sites join the same queue rather than having their own screen.
   *
   * A site is somebody asserting new premises exist, which is the same
   * judgement as a shopfront: does this photograph show the place the record
   * claims? Two screens asking one question means the smaller queue is the one
   * nobody remembers to open.
   */
  for (const s of sites) {
    const status = str(s.custom_location_status) ?? str(s.location_status);
    if (status !== 'Pending Verification') continue;
    const owningRep = str(s.custom_sales_person) ?? str(s.sales_person);
    if (reps && reps.length && owningRep && !reps.includes(owningRep)) continue;
    // The owner is the customer if set, otherwise the lead. Heading a card with
    // a blank tells the manager nothing about what they are approving.
    const owner = str(s.customer) ?? str(s.lead);
    const siteName = str(s.site_name) ?? str(s.title) ?? String(s.name);
    out.push({
      kind: 'site',
      id: String(s.name),
      name: owner ? `${siteName} — ${owner}` : siteName,
      rep: owningRep,
      capturedBy: str(s.custom_location_captured_by) ?? owningRep,
      route: str(s.route) ?? str(s.custom_sales_route),
      latitude: Number(s.custom_latitude ?? s.latitude) || 0,
      longitude: Number(s.custom_longitude ?? s.longitude) || 0,
      bannerPhoto: str(s.custom_banner_photo) ?? str(s.banner_photo),
      address: str(s.custom_address) ?? str(s.address),
    });
  }

  /*
   * The shop photo is usually an ATTACHMENT, not a field.
   *
   * The field-sales app uploads it as a File against the Lead or Customer and
   * leaves `custom_banner_photo` empty — CRM-LEAD-2026-04116 is the proof: the
   * field is null and `lead_bannereedd65.jpg` is attached in the same second
   * the lead was created. The records that *do* carry the field are legacy
   * imports from salesfokuz, a different system.
   *
   * Read the field alone and every recent capture looks photo-less, which is
   * exactly the queue a manager most needs to see.
   *
   * The attachment wins where both exist: a re-captured shop gets a new
   * attachment while the stale legacy field stays put, and showing the old
   * photo for a re-shot place is the failure that actually misleads.
   */
  const ids = out.map((o) => o.id);
  if (ids.length) {
    const files = await listDocs<Record<string, unknown>>(DOCTYPE.file, {
      fields: ['name', 'file_url', 'attached_to_name', 'attached_to_doctype', 'creation'],
      filters: [['attached_to_name', 'in', ids]],
      orderBy: 'creation desc',
      limit: 0,
    }).catch(() => [] as Record<string, unknown>[]);

    // `creation desc` means the first one seen per record is the newest.
    const newest = new Map<string, string>();
    for (const f of files) {
      const owner = str(f.attached_to_name);
      const url = str(f.file_url);
      if (!owner || !url || newest.has(owner)) continue;
      newest.set(owner, url);
    }
    for (const o of out) {
      const attached = newest.get(o.id);
      if (attached) o.bannerPhoto = attached;
    }
  }

  return out;
}

/** Orders raised by a set of reps. No reps means every order. */
async function listTeamOrders(reps?: string[]): Promise<TeamOrder[]> {
  const filters: Filter[] = [];
  if (reps && reps.length) filters.push([SALES_ORDER_FIELD.rep, 'in', reps]);

  const rows = await listDocs<Record<string, unknown>>(DOCTYPE.salesOrder, {
    fields: ['name', ...Object.values(SALES_ORDER_FIELD)],
    filters,
    orderBy: `${SALES_ORDER_FIELD.placedOn} desc`,
    limit: 0,
  }).catch(ifMissing<Record<string, unknown>[]>([], DOCTYPE.salesOrder));

  return rows.map(toTeamOrder);
}

function toTeamOrder(r: Record<string, unknown>): TeamOrder {
  return {
    id: String(r.name),
    customer: str(r[SALES_ORDER_FIELD.customer]) ?? '',
    customerName: str(r[SALES_ORDER_FIELD.customerName]) ?? str(r[SALES_ORDER_FIELD.customer]) ?? '',
    rep: str(r[SALES_ORDER_FIELD.rep]) ?? '',
    unit: str(r[SALES_ORDER_FIELD.unit]),
    placedOn: (str(r[SALES_ORDER_FIELD.placedOn]) ?? '').slice(0, 10),
    deliveryDate: (str(r[SALES_ORDER_FIELD.deliveryDate]) ?? '').slice(0, 10) || undefined,
    total: Number(r[SALES_ORDER_FIELD.total]) || 0,
    poStatus: str(r[SALES_ORDER_FIELD.poStatus]) ?? '',
    productionStatus: str(r[SALES_ORDER_FIELD.productionStatus]),
    combinedOrder: str(r[SALES_ORDER_FIELD.combinedOrder]),
    ratesApproved: Number(r[SALES_ORDER_FIELD.ratesApproved]) === 1,
    sapSalesOrder: str(r[SALES_ORDER_FIELD.sapSalesOrder]),
    sapSalesOrderStatus: str(r[SALES_ORDER_FIELD.sapSalesOrderStatus]),
    mtSalesOrder: notNull(str(r[SALES_ORDER_FIELD.mtSalesOrder])),
    mtSyncError: notNull(str(r[SALES_ORDER_FIELD.mtSyncError])),
    mtInvoice: notNull(str(r[SALES_ORDER_FIELD.mtInvoice])),
    sapOrderStatus: notNull(str(r[SALES_ORDER_FIELD.sapOrderStatus])),
    sapSyncError: notNull(str(r[SALES_ORDER_FIELD.sapSyncError])),
    sapInvoice: str(r[SALES_ORDER_FIELD.sapInvoice]),
    // Frappe reads an unset field back as the string 'null' on some paths,
    // which would print literally as the rep's commitment.
    creditCommitment: notNull(str(r[SALES_ORDER_FIELD.creditCommitment])),
    creditCommitmentDue: notNull(str(r[SALES_ORDER_FIELD.creditCommitmentDue]))?.slice(0, 10),
    gmApprovedBy: notNull(str(r[SALES_ORDER_FIELD.gmApprovedBy])),
    gmApprovedOn: notNull(str(r[SALES_ORDER_FIELD.gmApprovedOn])),
  };
}

function notNull(s: string | undefined): string | undefined {
  return s === 'null' ? undefined : s;
}

/** One order with its lines, for the approval screen. */
async function getSalesOrder(id: string): Promise<OrderDetail> {
  return toOrderDetail(await getDoc<Record<string, unknown>>(DOCTYPE.salesOrder, id));
}

/**
 * A Sales Order document, as the detail screen models it.
 *
 * Shared by every read and every write so a screen showing a just-saved order
 * cannot disagree with the same screen after a refresh.
 */
function toOrderDetail(doc: Record<string, unknown>): OrderDetail {
  const items = Array.isArray(doc.items) ? (doc.items as Record<string, unknown>[]) : [];
  return {
    ...toTeamOrder(doc),
    proformaStatus: str(doc.custom_proforma_status),
    changedAfterApproval: Number(doc.custom_changed_after_approval) === 1,
    placedAt: str(doc.custom_order_placed_at),
    lines: items.map(toOrderLine),
    sapSalesOrder: str(doc[SALES_ORDER_FIELD.sapSalesOrder]),
    sapSalesOrderStatus: str(doc[SALES_ORDER_FIELD.sapSalesOrderStatus]),
    sapInvoice: str(doc[SALES_ORDER_FIELD.sapInvoice]),
    sapInvoiceDate: str(doc[SALES_ORDER_FIELD.sapInvoiceDate]),
    sapSyncedAt: str(doc.custom_sap_synced_at),
    sapSyncError: str(doc.custom_sap_sync_error),
  };
}

function toOrderLine(r: Record<string, unknown>): OrderLine {
  const n = (k: string) => Number(r[k]) || 0;
  return {
    id: String(r.name),
    itemCode: str(r.item_code) ?? '',
    itemName: str(r.item_name) ?? str(r.item_code) ?? '',
    itemGroup: str(r.item_group),
    category: str(r[SALES_ORDER_ITEM_FIELD.category]),
    qty: n('qty'),
    uom: str(r.uom),
    rate: n('rate'),
    amount: n('amount'),
    ratePerKg: n(SALES_ORDER_ITEM_FIELD.ratePerKg),
    totalWeight: n(SALES_ORDER_ITEM_FIELD.totalWeight),
    rolls: n(SALES_ORDER_ITEM_FIELD.rolls),
    looseBelts: n(SALES_ORDER_ITEM_FIELD.looseBelts),
    packingNote: str(r[SALES_ORDER_ITEM_FIELD.packingNote]),
    rateApproved: Number(r[SALES_ORDER_ITEM_FIELD.rateApproved]) === 1,
    fulfilmentMode: str(r[SALES_ORDER_ITEM_FIELD.fulfilmentMode]),
    productionStage: str(r[SALES_ORDER_ITEM_FIELD.productionStage]),
    stockStage: str(r[SALES_ORDER_ITEM_FIELD.stockStage]),
    agedBatch: str(r[SALES_ORDER_ITEM_FIELD.agedBatch]),
    dispatchedRolls: n(SALES_ORDER_ITEM_FIELD.dispatchedRolls),
    dispatchedLooseBelts: n(SALES_ORDER_ITEM_FIELD.dispatchedLooseBelts),
    dispatchShortReason: str(r[SALES_ORDER_ITEM_FIELD.dispatchShortReason]),
    sapInvoice: str(r[SALES_ORDER_ITEM_FIELD.sapInvoice]),
    sapInvoiceDate: str(r[SALES_ORDER_ITEM_FIELD.sapInvoiceDate]),
  };
}

/**
 * What a decision is.
 *
 * `approve` is the sales manager's push to SAP. `gmPush` is the GM's
 * approval, which pushes to SAP in the same step (17 Nov 2026). `gmApprove`
 * was the GM's approval that sent the order back to the sales manager at
 * `Pending Final Approval`; since 7 Dec 2026 it is taken as `gmPush`
 * (credit_commitment.json).
 */
export type OrderDecision = 'approve' | 'gmApprove' | 'gmPush' | 'reject' | 'escalate';

/**
 * Decide an order.
 *
 * Approving to SAP writes THREE things, not one:
 *
 *   - `custom_po_status` to the approved string,
 *   - `custom_rate_approved = 1` on the order, and
 *   - `custom_rate_approved = 1` on **every line**.
 *
 * The per-line stamp is the only way the app can later tell a price that was
 * signed off from one the rep typed afterwards. Skipping it silently unlocks
 * every rate on the order.
 *
 * The GM's approval locks nothing and pushes nothing. It saves any rate the GM
 * moved, stamps who approved and when, makes the rep's condition, and hands
 * the order back to the sales manager.
 *
 * The lines are re-read here rather than taken from the screen: a rep may have
 * edited the order since it was opened, and re-sending a stale `items` array
 * would revert their change while approving it.
 */
async function decideSalesOrder(input: {
  id: string;
  decision: OrderDecision;
  /** Per-line rate edits, keyed by the child row name. */
  rateEdits?: Record<string, number>;
  /** Whose decision this is. Only the GM may move an already-approved price. */
  role?: string;
  /**
   * The GM's terms, when approving. Required when the order carries the rep's
   * commitment — the approval turns it into their condition — and optional
   * otherwise, as it always was.
   */
  condition?: { text: string; dueDate: string };
  /** Who is deciding, as a display name, for `set_by` and `custom_gm_approved_by`. */
  by?: string;
}): Promise<OrderDetail & { conditionSaved?: boolean }> {
  const doc = await getDoc<Record<string, unknown>>(DOCTYPE.salesOrder, input.id);
  const items = Array.isArray(doc.items) ? (doc.items as Record<string, unknown>[]) : [];

  // The GM's approval is both: the approval (stamp, condition) and the push
  // (status, rates locked, the order sync). Since 7 Dec 2026 there is no
  // other - the user: once the GM or the Manager has approved, the order goes
  // to SAP whatever happens - so a caller still asking for the plain
  // `gmApprove`, which handed the order back to the sales manager and left
  // SAL-ORD-2026-00195 out of SAP for four days, gets the push.
  const decision: OrderDecision = input.decision === 'gmApprove' ? 'gmPush' : input.decision;
  const gmPushing = decision === 'gmPush';
  const approving = decision === 'approve' || gmPushing;
  const gmApproving = gmPushing;
  const isGm = input.role === 'general_manager';
  const storedStatus = str(doc[SALES_ORDER_FIELD.poStatus]);

  /*
   * Who may take this decision, asked of the order and the customer AS
   * STORED — not of what the page loaded — and through the same
   * `orderActions` the page draws its buttons from. There is no Server Script
   * on this site, so the page hiding Approve from a sales manager is not what
   * stops them; this is.
   *
   * The customer is only read when the answer depends on it: a sales
   * manager's approve or escalate on an order the GM has not approved. If it
   * cannot be read the decision is refused, because the failure that costs
   * least is a retry, not an over-limit order sent to SAP on nobody's
   * authority.
   */
  let overLimit = false;
  if (
    input.role === 'sales_manager' &&
    input.decision !== 'reject' &&
    storedStatus !== PO_STATUS.finalApproval
  ) {
    /*
     * Since 17 Nov 2026 the server decides where an order goes (the 10-day
     * payment commitment ladder, payment_commitment.json): only its 'gm' route
     * takes Approve away from the sales manager. An order that needs a
     * commitment may be approved with one - manna_payment_commitment_order
     * refuses the save without it. Unreadable: refused, never waved through.
     */
    const route = await getOrderRoute(input.id).catch(() => null);
    if (!route) {
      throw new Error(
        "Could not read the customer's credit position, so this was not saved. Try again.",
      );
    }
    overLimit = route.route === 'gm';
  }
  const allowed = orderActions(input.role, storedStatus, overLimit);
  if (!allowed[decision]) {
    throw new Error(
      decision === 'approve' && isGm
        ? GM_DOES_NOT_PUSH
        : approving && overLimit
          ? SALES_MANAGER_CANNOT_APPROVE
          : 'This order is not yours to decide in its current state. Refresh it to see where it is.',
    );
  }

  /*
   * With the rep's commitment on the order, the GM's approval makes it their
   * condition — reworded if the GM likes, but not dropped. Refused before
   * anything is written, so there is never an approved order whose promise
   * went missing on the way.
   */
  const commitment = notNull(str(doc[SALES_ORDER_FIELD.creditCommitment]));
  if (gmApproving) {
    const problem = approvalConditionProblem(commitment, input.condition?.text);
    if (problem) throw new Error(problem);
  }

  const status = approving
    ? PO_STATUS.approved
    : decision === 'reject'
      ? PO_STATUS.rejected
      : PO_STATUS.pendingGm;

  /*
   * Pushing an order the GM approved goes at the GM's figures. The sales
   * manager's screen shows them read-only; this is what holds if it did not.
   */
  const rateEdits = storedStatus === PO_STATUS.finalApproval && !isGm ? undefined : input.rateEdits;

  const nextItems = items.map((l) => {
    const edited = rateEdits?.[String(l.name)];
    const next: Record<string, unknown> = { ...l };

    /*
     * Both gates are re-checked against the line **as stored**, never against
     * what the page had loaded. There are no Server Scripts on this site, so
     * this is the only thing between a stale tab and a price that was signed
     * off being quietly moved.
     */
    const lockedNow = Number(l[SALES_ORDER_ITEM_FIELD.rateApproved]) === 1;
    const mayPrice = rateEditable(input.role, lockedNow);

    const qty = Number(l.qty) || 0;
    const weight = Number(l[SALES_ORDER_ITEM_FIELD.totalWeight]) || 0;

    // Per kg, before any discount. An edit replaces it; otherwise it stands.
    const perKg =
      mayPrice && edited != null && edited > 0
        ? edited
        : Number(l[SALES_ORDER_ITEM_FIELD.ratePerKg]) || 0;

    /*
     * ERPNext holds one qty and one rate, but tread rubber is counted in
     * rolls and priced by the kilogram. Keeping
     * `qty x rate == totalWeight x ratePerKg` is what makes the order total
     * agree with the proforma; writing ratePerKg alone would leave the two
     * describing different money.
     */
    // Solution is priced per can, not by its litres - see `unitRateFor`.
    const perUnitBefore = unitRateFor({
      category: l[SALES_ORDER_ITEM_FIELD.category],
      qty,
      weight,
      ratePerKg: perKg,
      fallback: Number(l[SALES_ORDER_ITEM_FIELD.priceListRate]) || Number(l.rate) || 0,
    });

    /*
     * The rate is already net.
     *
     * A per-line discount used to be read off the row and re-applied to the
     * (possibly new) rate, so the two could never contradict each other. The
     * feature went on 17 September 2026 — the rep types the rate after
     * discount — so approval writes one figure and zeroes the discount fields
     * explicitly, which stops ERPNext deriving a phantom discount from a
     * price-list rate left over on the row.
     */
    if (perKg > 0) next[SALES_ORDER_ITEM_FIELD.ratePerKg] = perKg;
    Object.assign(next, {
      price_list_rate: perUnitBefore,
      discount_percentage: 0,
      discount_amount: 0,
      rate: perUnitBefore,
      amount: round2(qty * perUnitBefore),
    });

    // Only the push to SAP locks a rate. A rejection leaves the prices
    // editable so the rep can fix what was wrong with them, and the GM's
    // approval leaves them to the sales manager's push.
    if (approving) next[SALES_ORDER_ITEM_FIELD.rateApproved] = 1;
    return next;
  });

  const saved = await updateDoc<Record<string, unknown>>(DOCTYPE.salesOrder, input.id, {
    [SALES_ORDER_FIELD.poStatus]: status,
    [SALES_ORDER_FIELD.ratesApproved]: approving ? 1 : 0,
    items: nextItems,
    /*
     * Whose approval the sales manager is acting on. Stamped by the GM's
     * approval, kept through the push as the record, and cleared by a
     * rejection or a fresh escalation — either means the approval no longer
     * stands.
     */
    ...(gmApproving
      ? {
          [SALES_ORDER_FIELD.gmApprovedBy]: input.by || 'General Manager',
          [SALES_ORDER_FIELD.gmApprovedOn]: frappeNow(),
        }
      : approving
        ? {}
        : { [SALES_ORDER_FIELD.gmApprovedBy]: '', [SALES_ORDER_FIELD.gmApprovedOn]: null }),
  });

  /*
   * The push is what puts an order in front of the factory, so it raises the
   * order flag itself. From 24 Sep 2026 there is no timed sweep: this request,
   * or somebody pressing Sync, is the only thing that pushes an approved order
   * to SAP. The GM's approval raises it too: since 7 Dec 2026 it is the push.
   *
   * Nothing here talks to SAP — Frappe Cloud has no route to that LAN. This
   * raises the same flag the header's Sync button raises, and the on-prem
   * watcher picks it up within 15 seconds. The Server Script always raises it,
   * even inside the cooldown, so an approval is never dropped for timing.
   *
   * Deliberately not awaited for correctness: the approval is already saved
   * and must stand whether or not the request lands. If the request itself
   * fails the order waits for the next press of Sync — nothing sweeps it up
   * any more — which is why the failure is logged, not silently eaten. The
   * phone does the same in `approveSalesOrderPO`.
   */
  if (approving) {
    void requestOrderSync().catch((e: unknown) => {
      console.warn('Approved, but could not ask SAP to pick it up — press Sync.', e);
    });
  }

  /*
   * The GM's terms become the rep's condition at the GM's approval — that is
   * the credit decision, and the rep can start on the promise straight away.
   * Written after the approval and never able to undo it: an approval the GM
   * believes they gave, reversed because a condition would not save, is the
   * worse failure. The page is told whether it landed so it can offer to save
   * it again.
   */
  let conditionSaved: boolean | undefined;
  const terms = input.condition?.text.trim();
  if (gmApproving && terms) {
    conditionSaved = await upsertOrderCondition({
      salesOrder: input.id,
      customer: str(doc[SALES_ORDER_FIELD.customer]) ?? '',
      salesPerson: str(doc[SALES_ORDER_FIELD.rep]) ?? '',
      condition: terms,
      // `due_date` is mandatory on the doctype, so an emptied date field falls
      // back to what the GM was offered rather than failing the save.
      dueDate:
        input.condition?.dueDate ||
        defaultConditionDue(str(doc[SALES_ORDER_FIELD.creditCommitmentDue]), serverNow()),
      setBy: input.by || 'General Manager',
    });
  }

  /*
   * A GM who rejects — including one withdrawing their own approval before the
   * push — leaves nothing owed. Closing is the GM's act alone, and this is the
   * GM acting, so the rule in credit_condition.json holds.
   */
  if (input.decision === 'reject' && isGm) {
    await closeOrderConditions(input.id, input.by || 'General Manager');
  }

  return { ...toOrderDetail(saved), conditionSaved };
}

/**
 * One condition per order, however many times the GM approves it.
 *
 * An order the GM approved and someone then edited goes back to the GM, who
 * approves it again. A second condition for the same order would have the rep
 * owing the same promise twice, so a live one is reused: reworded and redated
 * while the rep has not answered it, left alone once they have.
 */
async function upsertOrderCondition(input: {
  salesOrder: string;
  customer: string;
  salesPerson: string;
  condition: string;
  dueDate: string;
  setBy: string;
}): Promise<boolean> {
  try {
    const live = (await listCreditConditions({ salesOrder: input.salesOrder })).filter(
      (c) => c.status !== COND_CLOSED,
    );
    if (live.length) {
      const c = live[0];
      if (c.status === COND_OPEN) {
        await updateDoc(DOCTYPE.creditCondition, c.id, {
          condition: input.condition,
          due_date: input.dueDate,
          set_by: input.setBy,
          set_on: frappeNow(),
        });
      }
      return true;
    }
  } catch {
    // Could not look — fall through and make one. A duplicate the GM can
    // close beats an approval with no condition behind it.
  }
  const made = await addCreditCondition({ ...input });
  return made !== null;
}

/** Close whatever is still owed on an order the GM has rejected. Best-effort. */
async function closeOrderConditions(salesOrder: string, by: string): Promise<void> {
  try {
    const live = (await listCreditConditions({ salesOrder })).filter(
      (c) => c.status !== COND_CLOSED,
    );
    await Promise.all(
      live.map((c) =>
        decideCreditCondition({
          id: c.id,
          action: 'close',
          role: 'general_manager',
          note: 'The GM rejected the order, so nothing is owed on it.',
          by,
        }),
      ),
    );
  } catch (e) {
    console.warn('Rejected, but could not close the condition on it — close it by hand.', e);
  }
}

/**
 * Take back a rejection.
 *
 * Writes the status and nothing else. A rejection never locked a rate — only
 * an approval stamps `rateApproved`, see `decideSalesOrder` — so there is
 * nothing on the lines to undo, and rewriting them here would re-derive
 * prices the manager never touched.
 *
 * The order goes back to `Pending Approval`, the same state a rep's edit
 * leaves it in (`saveOrderLines`). Restoring whatever status it carried
 * *before* the rejection would need somewhere to have stored it and there is
 * no field for that; one "waiting on you" state beats a second one meaning
 * the same thing.
 */
async function undoOrderRejection(orderId: string): Promise<OrderDetail> {
  /*
   * Only a rejection is undone. Checked as stored (26 Sep 2026): an Undo left
   * on screen after the order moved on — resubmitted, sent to the GM, or
   * approved by the GM — would otherwise pull it back to Pending Approval and
   * reopen it to the rep and the sales manager.
   */
  const doc = await getDoc<Record<string, unknown>>(DOCTYPE.salesOrder, orderId);
  if (str(doc[SALES_ORDER_FIELD.poStatus]) !== PO_STATUS.rejected) {
    throw new Error('This order is no longer rejected, so there is nothing to undo. Refresh to see where it is now.');
  }
  const saved = await updateDoc<Record<string, unknown>>(DOCTYPE.salesOrder, orderId, {
    [SALES_ORDER_FIELD.poStatus]: 'Pending Approval',
    [SALES_ORDER_FIELD.ratesApproved]: 0,
  });
  return toOrderDetail(saved);
}

/**
 * What every item has available to promise.
 *
 * Read whole rather than per item: an order has a handful of lines but the
 * screen has to answer "could this have come off the shelf?" for every one of
 * them at once, and one small request beats N round trips to a shared Frappe
 * instance.
 *
 * This read two doctypes until 17 September 2026 — `Manna Minimum Stock Item`
 * for the target and `Manna Minimum Stock Batch` for the shelf, with a long
 * warning about never confusing the two. Both are gone. The batches were a
 * hand-typed snapshot from 10 September and every pool row held a minimum of
 * zero, so the target was never a target and the shelf was a week stale. The
 * warehouse is the shelf now, and `Sync-HitechStockToTreads.ps1` refreshes it
 * from SAP at *available to promise* — on hand, less what
 * SAP has committed to open orders — whenever somebody presses Sync (there is
 * no timer from 24 Sep 2026, so the shelf is as fresh as the last press).
 */
async function listMinimumStock(): Promise<MinStockLine[]> {
  /*
   * A failure propagates. It was caught here and turned into an empty list,
   * and when the warehouse read began failing on 18 September the stock page
   * said "SAP has nothing available to promise" over 384 stocked items. The
   * callers that can live without stock — the order page — catch it
   * themselves; the stock page shows the error.
   */
  const stock = await listWarehouseStock();

  return stock.map((s) => ({
    itemCode: s.itemCode,
    itemName: s.itemName,
    itemGroup: s.itemGroup,
    kg: s.kg,
    uom: s.uom,
    availableRolls: s.converted.known ? s.converted.rolls : 0,
    availableBelts: s.converted.known ? s.converted.looseBelts : 0,
    // The split needs it: a belt is cut from a roll, and without the pack size
    // a line for one belt is sent to production while whole rolls sit on the
    // shelf.
    beltsPerRoll: s.beltsPerRoll,
    // `stockFromKg` refuses to divide when an item has no weights, and that
    // refusal is carried through rather than flattened to a zero. The screens
    // say "not set up" for those, which is a different sentence from "none
    // left" and wants a different thing doing about it.
    weightsKnown: s.converted.known,
  }));
}

/**
 * The stock list as a Manna Treads rep's phone shows it — the "App Stock"
 * page every login has (17 Dec 2026). The same warehouse read as
 * `listMinimumStock`, narrowed to the phone's catalogue by `asOnThePhone`;
 * the catalogue read is the phone's own `Api.getItems` filter.
 */
async function listPhoneStock(): Promise<MinStockLine[]> {
  const [stock, items] = await Promise.all([
    listMinimumStock(),
    listDocs<Record<string, unknown>>(DOCTYPE.item, {
      fields: ['name', ITEM_FIELD.units],
      filters: [
        ['disabled', '=', 0],
        ['is_sales_item', '=', 1],
      ],
      limit: 0,
    }),
  ]);
  return asOnThePhone(stock, new Map(items.map((i) => [String(i.name), i[ITEM_FIELD.units]])));
}

/*
 * A block of *production run* machinery stood here until 17 September 2026.
 *
 * A run was a second pool: the production manager recorded "20 rolls of this
 * are being made", reps claimed out of it against their own counter, the run
 * carried a stage that was pushed down onto every line claimed against it,
 * and receiving it turned those claims into ordinary shelf bookings. Four
 * functions — `recordProductionRun`, `claimFromRun`, `setRunStage`,
 * `receiveRun` — plus a compare-and-swap protecting the claim counter.
 *
 * Every one of them wrote to `Manna Minimum Stock Item`, and the only screen
 * that called them was the production manager's minimum-stock page. Both are
 * gone: the pool held a minimum of zero on all 129 rows, and production is
 * tracked against the SAP production order on each line now, which the sync
 * pulls back. `claimFromRun` had no caller at all by the end.
 */

/**
 * The sellable catalogue, for the order editor's item picker.
 *
 * Filtered on the **Item** category vocabulary (`Precured`, `HOT`, …), not the
 * order line's (`PCTR`, `CTR`, …). Those are different Select lists on the same
 * field name and nothing on the site reconciles them — filtering by the order
 * codes matches zero rows and hands back an empty catalogue that looks like a
 * permissions problem.
 */
async function listItemOptions(): Promise<ItemOption[]> {
  const rows = await listDocs<Record<string, unknown>>(DOCTYPE.item, {
    fields: [
      'name',
      'item_name',
      'item_group',
      'stock_uom',
      ITEM_FIELD.category,
      ITEM_FIELD.weightPerBelt,
      ITEM_FIELD.beltsPerRoll,
      ITEM_FIELD.weightPerRoll,
      ITEM_FIELD.packLitres,
      ITEM_FIELD.sapCode,
      ITEM_FIELD.weightStatus,
    ],
    filters: [
      ['disabled', '=', 0],
      ['is_sales_item', '=', 1],
    ],
    limit: 0,
  });

  const out: ItemOption[] = [];
  for (const r of rows) {
    const n = (k: string): number | undefined => {
      const v = Number(r[k]);
      return Number.isFinite(v) && v > 0 ? v : undefined;
    };
    const itemCategory = str(r[ITEM_FIELD.category]);
    const mapped =
      ITEM_CATEGORY_TO_LINE[itemCategory as keyof typeof ITEM_CATEGORY_TO_LINE] ??
      inferCategory(`${r.name ?? ''} ${r.item_name ?? ''} ${r.item_group ?? ''}`);
    // An item nobody can classify cannot be priced by any of the four rule
    // sets, so it is left out rather than defaulted into one of them.
    if (!mapped) continue;

    const weights = normaliseWeights({
      weightPerBelt: n(ITEM_FIELD.weightPerBelt),
      beltsPerRoll: n(ITEM_FIELD.beltsPerRoll),
      weightPerRoll: n(ITEM_FIELD.weightPerRoll),
    });

    out.push({
      code: String(r.name),
      name: String(r.item_name ?? r.name),
      category: mapped as ProductCategory,
      itemCategory,
      itemGroup: str(r.item_group),
      uom: str(r.stock_uom) ?? 'Kg',
      ...weights,
      packLitres: n(ITEM_FIELD.packLitres),
      sapCode: str(r[ITEM_FIELD.sapCode]),
      weightStatus: str(r[ITEM_FIELD.weightStatus]),
    });
  }
  return out.sort((a, b) => a.name.localeCompare(b.name));
}

/**
 * Set one line's fulfilment mode.
 *
 * Written through the parent because Frappe refuses a direct write to a child
 * table — `Sales Order Item` answers 403 to its own endpoint. The order is
 * re-read first so a rep's concurrent edit is not reverted by sending back a
 * stale `items` array.
 */
async function setFulfilmentMode(input: {
  orderId: string;
  lineId: string;
  mode: string;
}): Promise<OrderDetail> {
  const doc = await getDoc<Record<string, unknown>>(DOCTYPE.salesOrder, input.orderId);
  const items = Array.isArray(doc.items) ? (doc.items as Record<string, unknown>[]) : [];

  const nextItems = items.map((l) =>
    String(l.name) === input.lineId
      ? { ...l, [SALES_ORDER_ITEM_FIELD.fulfilmentMode]: input.mode }
      : l,
  );

  const saved = await updateDoc<Record<string, unknown>>(DOCTYPE.salesOrder, input.orderId, {
    items: nextItems,
  });
  return toOrderDetail(saved);
}

/** One edited or added line, as the order editor hands it over. */
export interface OrderLineWrite {
  /** The existing child row's name, or undefined for a line being added. */
  id?: string;
  itemCode: string;
  qty: number;
  rate: number;
  amount: number;
  ratePerKg: number;
  totalWeight: number;
  rolls: number;
  looseBelts: number;
  category: string;
  packingNote: string;
  uom: string;
  fulfilmentMode?: string;
}

/**
 * Replace an order's lines with an edited set.
 *
 * The whole `items` array is sent because that is the only way Frappe accepts
 * a child table: rows present are kept or updated, rows omitted are **deleted**.
 * That makes a removal trivial and a mistake expensive, so the caller passes
 * the complete intended set, never a delta.
 *
 * Existing rows keep their `name` so their history and any per-line approval
 * survive; a new row is sent without one and Frappe names it.
 */
/*
 * `setLineDiscount` stood here until 17 September 2026.
 *
 * The sales manager could knock a percentage off any line at approval, and it
 * was written there and then rather than held until the decision — on the
 * phone the figure applied as soon as it was entered, and a dashboard that
 * queued it would have left a manager who set a discount and walked away
 * believing they had given one.
 *
 * The whole feature is gone from both apps. The sales team now types the rate
 * AFTER discount, so the quoted rate is already net and there is one number
 * on a line instead of three. That is also what reaches SAP: the sync sends
 * `amount / custom_total_weight` with DiscountPercent always 0.
 *
 * Legacy lines keep whatever `discount_percentage` they were saved with —
 * `SAL-ORD-2026-00135` still reads 10% — and nothing displays or re-applies
 * it. Their `amount` was always the net figure, so they price correctly
 * regardless.
 */

/*
 * `holdFromShelf` stood here until 17 September 2026.
 *
 * It brought an order's reservation on one item up or down to what the line
 * asked for, with a compare-and-swap on the pool's reserved counter, because
 * editing a line here used to rewrite the Sales Order and nothing else —
 * raising `155 MSR 87` from one roll to two left the hold at one while three
 * rolls sat free on the shelf, so the order read as needing a roll made.
 *
 * SAP commits stock against its own sales order now, and does it against the
 * quantities on that order, so an edit that reaches SAP moves the commitment
 * with it. There is nothing left here to keep in step.
 */

async function saveOrderLines(input: {
  orderId: string;
  lines: OrderLineWrite[];
  /** Who is saving — the stage-of-approval gate below depends on it. */
  role: string | undefined;
}): Promise<OrderDetail> {
  const doc = await getDoc<Record<string, unknown>>(DOCTYPE.salesOrder, input.orderId);

  /*
   * Checked against the order AS STORED, not against what the page loaded —
   * a manager can approve while somebody else sits on the edit screen.
   *
   * An approved order belongs to SAP from then on, and nothing here can reach
   * it: the sync only ever CREATES a SAP order, never updates one. A write
   * accepted at this point would change the ERPNext document, show a new
   * quantity, and leave the factory building the old one.
   */
  if (isApproved(str(doc[SALES_ORDER_FIELD.poStatus]))) {
    const sap = str(doc[SALES_ORDER_FIELD.sapSalesOrder]);
    throw new Error(
      'This order is approved and is with the factory, so it cannot be changed here' +
        (sap ? ` — quote SAP order ${sap}` : '') +
        '. Ring the manufacturing team to drop or reduce an item.',
    );
  }

  /*
   * And by stage of escalation (26 Sep 2026, order_locked_after_approval.json
   * `by_role`): with the GM, only the GM may change it; once the GM has
   * approved it, nobody may. Checked as stored, like the approval above — the
   * sales manager may have sent it to the GM while this page sat open.
   */
  const storedStatus = str(doc[SALES_ORDER_FIELD.poStatus]);
  if (!statusAllowsEdit(storedStatus, input.role)) {
    throw new Error(
      escalationLockReason(storedStatus, input.role) ??
        'You cannot change this order at this stage of approval.',
    );
  }

  const existing = Array.isArray(doc.items) ? (doc.items as Record<string, unknown>[]) : [];
  const byName = new Map(existing.map((l) => [String(l.name), l]));

  const items = input.lines.map((l) => {
    // Spread the stored row first so warehouse, HSN code, tax fields and the
    // rest survive an edit — rebuilding a line from scratch would drop them.
    const base = l.id ? (byName.get(l.id) ?? {}) : {};

    /*
     * One rate, which is already net.
     *
     * A discount granted earlier used to be carried across a quantity or rate
     * change and re-applied to the new figure. There are no discounts to carry
     * since 17 September 2026 — the rate the rep types is the rate after
     * discount — so the editor's figure goes in as-is.
     *
     * `price_list_rate` and `discount_percentage` are written explicitly
     * rather than left alone, so ERPNext's own pricing cannot derive a phantom
     * discount from a stale price-list rate sitting on the row.
     */
    const money = {
      price_list_rate: l.rate,
      discount_percentage: 0,
      discount_amount: 0,
      rate: l.rate,
      amount: round2(l.qty * l.rate),
    };

    return {
      ...base,
      item_code: l.itemCode,
      qty: l.qty,
      ...money,
      uom: l.uom,
      conversion_factor: 1,
      delivery_date: str(doc.delivery_date),
      [SALES_ORDER_ITEM_FIELD.category]: l.category,
      [SALES_ORDER_ITEM_FIELD.rolls]: l.rolls,
      [SALES_ORDER_ITEM_FIELD.looseBelts]: l.looseBelts,
      [SALES_ORDER_ITEM_FIELD.totalWeight]: l.totalWeight,
      [SALES_ORDER_ITEM_FIELD.ratePerKg]: l.ratePerKg,
      [SALES_ORDER_ITEM_FIELD.packingNote]: l.packingNote,
      [SALES_ORDER_ITEM_FIELD.fulfilmentMode]: l.fulfilmentMode ?? '',
      // Cleared to match the order going back to Pending below. A line still
      // flagged approved under an unapproved order reads as a locked price to
      // every screen that checks the line rather than the status.
      [SALES_ORDER_ITEM_FIELD.rateApproved]: 0,
    };
  });

  /*
   * An order already with the GM stays with the GM, and one the GM approved
   * goes back to them.
   *
   * The GM edits escalated orders before deciding them — that is half of why
   * the escalation reaches them — and sending every such edit back to
   * `Pending Approval` dropped the order out of their own queue and into the
   * sales manager's, who may not approve it (credit_commitment.json).
   *
   * Until 26 Sep 2026 an order the GM had approved could still be changed, and
   * went back to them with the approval cleared. Nobody may change one now
   * (the gate above), so there is no approval here to clear.
   */
  const toGm = storedStatus === PO_STATUS.pendingGm;

  const saved = await updateDoc<Record<string, unknown>>(DOCTYPE.salesOrder, input.orderId, {
    items,
    /*
     * Editing the lines changes the money, so the order goes back for a
     * decision and every line rate reopens. Leaving it approved would ship a
     * total nobody signed off — the exact failure `custom_changed_after_approval`
     * exists to catch.
     */
    [SALES_ORDER_FIELD.poStatus]: toGm ? PO_STATUS.pendingGm : PO_STATUS.pending,
    [SALES_ORDER_FIELD.ratesApproved]: 0,
  });
  /*
   * Saving the order used to be followed by a second pass that brought this
   * order's reservation on every item up to what its lines now asked for —
   * every line, not just the changed ones, because a line booked before the
   * shelf was refilled had been sitting under-held.
   *
   * SAP holds the stock now, against the quantities on its own copy of this
   * order, so the edit moves the commitment when it reaches SAP. There is
   * nothing to reconcile here.
   */

  return toOrderDetail(saved);
}

// ======================================================= approvals inbox ===

/**
 * Everything the manager owes a decision on **except orders**.
 *
 * Orders are decided in the order-review screen and nowhere else: that
 * decision needs the lines, the stock position and the credit picture, which
 * an inbox row cannot carry. Two places to decide would be two places to miss
 * one — so these four are only here, and orders are only there.
 *
 * The "Proforma credit release" queue went on 26 Sep 2026. A proforma held on
 * credit now unlocks when the GM approves the order
 * (`shared/fixtures/proforma_release.json`), so there is nothing for a sales
 * manager to release. No live order had ever used it.
 */
export type InboxKind = 'site';

export interface InboxItem {
  kind: InboxKind;
  id: string;
  title: string;
  rep?: string;
  party?: string;
  amount?: number;
  photo?: string;
  latitude?: number;
  longitude?: number;
  route?: string;
  address?: string;
}

async function listApprovalInbox(reps?: string[]): Promise<InboxItem[]> {
  // `Customer Site` has no rows yet and its field names are unverified, so it
  // is read with `*` rather than a named field list — an unknown field would
  // 417 and take the whole inbox down with it.
  const sites = await listDocs<Record<string, unknown>>(DOCTYPE.customerSite, {
    fields: ['*'],
    limit: 0,
  }).catch(() => [] as Record<string, unknown>[]);

  const out: InboxItem[] = [];

  for (const r of sites) {
    const status = str(r.custom_location_status) ?? str(r.location_status);
    if (status !== 'Pending Verification') continue;
    const owningRep = str(r.custom_sales_person) ?? str(r.sales_person);
    if (reps && reps.length && owningRep && !reps.includes(owningRep)) continue;
    // The owner is the customer if set, otherwise the lead. Heading the card
    // with a blank tells the manager nothing about what they are approving.
    const owner = str(r.customer) ?? str(r.lead) ?? 'unknown owner';
    const siteName = str(r.site_name) ?? str(r.name1) ?? String(r.name);
    out.push({
      kind: 'site',
      id: String(r.name),
      title: `Site: ${siteName} (${owner})`,
      rep: owningRep,
      party: owner,
      photo: str(r.custom_banner_photo) ?? str(r.banner_photo),
      latitude: Number(r.custom_latitude ?? r.latitude) || undefined,
      longitude: Number(r.custom_longitude ?? r.longitude) || undefined,
    });
  }

  return out;
}

/**
 * Decide one inbox item — a site. (Proforma releases went on 26 Sep 2026; see
 * `InboxKind`.)
 *
 * **Customer and lead locations are no longer here.** Capture is GPS-only and
 * self-verifying: the app writes the captured coordinates into the verified
 * fields at the moment of capture, so there is nothing left for a human to
 * judge. The queue only ever existed because a photograph needed someone to
 * confirm it matched the place, and a queue nobody can act on is worse than
 * none — the record sits at `Pending Verification` for ever and the verified
 * coordinates are never written at all.
 *
 * A **site** is different and keeps its approval: it is somebody asserting new
 * premises exist, not a pin on a shop already on the books.
 */
async function decideInboxItem(input: {
  kind: InboxKind;
  id: string;
  approve: boolean;
  latitude?: number;
  longitude?: number;
}): Promise<void> {
  // Approving copies the captured coordinates into the verified fields. Those
  // are what the 2 km punch-in check measures against; verifying without
  // copying them verifies nobody.
  //
  // Plain field names, not `custom_`-prefixed: `Customer Site` is a custom
  // doctype, so it has no prefix. See `CUSTOMER_SITE_FIELD`.
  await updateDoc(DOCTYPE.customerSite, input.id, {
    [CUSTOMER_SITE_FIELD.locationStatus]: input.approve ? 'Verified' : 'Not Captured',
    ...(input.approve
      ? {
          [CUSTOMER_SITE_FIELD.verifiedLatitude]: input.latitude,
          [CUSTOMER_SITE_FIELD.verifiedLongitude]: input.longitude,
        }
      : {}),
  });
}

/**
 * Capture a location — GPS only, and it verifies itself.
 *
 * One write, and the captured coordinates go straight into the verified fields
 * because there is no longer anything to check them against. No photo, no
 * queue, no approval.
 *
 * Which is exactly why it is guarded. The coordinates come from the *browser*,
 * and a manager's browser is at the office — pressing this on a shop 15 km away
 * used to write the office as that shop's verified position, silently making it
 * unpunchable for the rep standing in its doorway. `existingLatitude` /
 * `existingLongitude` let the rule see what is about to be overwritten; pass
 * them whenever the record already has a pin. See `domain/capture.ts`.
 */
async function captureLocation(input: {
  kind: 'customer' | 'lead';
  id: string;
  latitude: number;
  longitude: number;
  capturedBy?: string;
  existingLatitude?: number | null;
  existingLongitude?: number | null;
}): Promise<void> {
  const verdict = checkCapture({
    selfVerifying: true,
    latitude: input.latitude,
    longitude: input.longitude,
    existingLatitude: input.existingLatitude,
    existingLongitude: input.existingLongitude,
  });
  if (!verdict.allowed) throw new Error(verdict.message);

  const body = {
    custom_latitude: input.latitude,
    custom_longitude: input.longitude,
    custom_verified_latitude: input.latitude,
    custom_verified_longitude: input.longitude,
    custom_location_status: 'Verified',
    ...(input.capturedBy ? { custom_location_captured_by: input.capturedBy } : {}),
  };
  await updateDoc(
    input.kind === 'customer' ? DOCTYPE.customer : DOCTYPE.lead,
    input.id,
    body,
  );
}
// ---------------------------------------------------------- lead orders ---

/** Lead orders raised by a set of reps, within a date range. */
async function listLeadOrders(input: {
  reps?: string[];
  from?: string;
  to?: string;
}): Promise<LeadOrder[]> {
  const filters: Filter[] = [];
  if (input.reps?.length) filters.push([LEAD_ORDER_FIELD.rep, 'in', input.reps]);
  if (input.from && input.to) {
    filters.push([LEAD_ORDER_FIELD.orderDate, 'between', [input.from, input.to]]);
  }

  const rows = await listDocs<Record<string, unknown>>(DOCTYPE.leadOrder, {
    fields: ['name', ...Object.values(LEAD_ORDER_FIELD)],
    filters,
    orderBy: `${LEAD_ORDER_FIELD.orderDate} desc`,
    limit: 0,
  }).catch(ifMissing<Record<string, unknown>[]>([], DOCTYPE.leadOrder));

  return rows.map((r) => toLeadOrder(r, []));
}

function toLeadOrder(r: Record<string, unknown>, items: Record<string, unknown>[]): LeadOrder {
  return {
    id: String(r.name),
    lead: str(r[LEAD_ORDER_FIELD.lead]) ?? '',
    leadName: str(r[LEAD_ORDER_FIELD.leadName]) ?? str(r[LEAD_ORDER_FIELD.lead]) ?? '',
    rep: str(r[LEAD_ORDER_FIELD.rep]),
    orderDate: (str(r[LEAD_ORDER_FIELD.orderDate]) ?? '').slice(0, 10),
    total: Number(r[LEAD_ORDER_FIELD.total]) || 0,
    status: str(r[LEAD_ORDER_FIELD.status]) ?? '',
    poNumber: str(r[LEAD_ORDER_FIELD.poNumber]),
    approvalRemarks: str(r[LEAD_ORDER_FIELD.approvalRemarks]),
    lines: items.map((l) => {
      const qty = Number(l[LEAD_ORDER_ITEM_FIELD.qty]) || 0;
      const rate = Number(l[LEAD_ORDER_ITEM_FIELD.rate]) || 0;
      return {
        id: String(l.name),
        itemCode: str(l[LEAD_ORDER_ITEM_FIELD.itemCode]) ?? '',
        itemName: str(l[LEAD_ORDER_ITEM_FIELD.itemName]) ?? str(l[LEAD_ORDER_ITEM_FIELD.itemCode]) ?? '',
        qty,
        rate,
        /*
         * `amount` is a read-only Currency on a custom child table with
         * nothing behind it, so rows written before the app started sending it
         * hold zero. Falling back to qty x rate beats showing a manager a nil
         * order against rates the rep entered correctly.
         *
         * This used to go through the shared discount helpers so a lead order
         * was read by exactly the rules a customer order was. There are no
         * discounts to read since 17 September 2026 and `rate` is already net.
         */
        amount: Number(l[LEAD_ORDER_ITEM_FIELD.amount]) || round2(qty * rate),
      };
    }),
  };
}

async function getLeadOrder(id: string): Promise<LeadOrder> {
  const doc = await getDoc<Record<string, unknown>>(DOCTYPE.leadOrder, id);
  const items = Array.isArray(doc.items) ? (doc.items as Record<string, unknown>[]) : [];
  return toLeadOrder(doc, items);
}

/**
 * The fields a lead must have before it can become a customer.
 *
 * No GST number (the user, 3 Dec 2026): unregistered shops are invoiced B2C
 * and need none, and requiring one stranded their orders at approval. Same
 * rule as the phone's `missingLeadDetails`.
 */
export interface LeadGaps {
  address: boolean;
  route: boolean;
}

export function missingCount(g: LeadGaps): number {
  return Number(g.address) + Number(g.route);
}

/**
 * What this lead is still missing, read **live**.
 *
 * Checked at the moment of approval and not against whatever the page was
 * loaded with: a rep may have filled the gaps minutes ago, and a manager
 * blocked by stale data will go and ask them for something they already did.
 */
async function checkLeadGaps(leadId: string): Promise<LeadGaps> {
  const lead = await getDoc<Record<string, unknown>>(DOCTYPE.lead, leadId);
  return {
    address: !isLinkSet(str(lead[LEAD_FIELD.address])),
    route: !isLinkSet(str(lead[LEAD_FIELD.route])),
  };
}

/**
 * `createDoc`, keeping what the server said while it saved. A Server Script's
 * `msgprint` rides back on the insert as `_server_messages`, beside `data`,
 * and `createDoc` hands back `data` alone.
 */
async function createDocWithMessages(
  doctype: string,
  body: Record<string, unknown>,
): Promise<{ doc: Record<string, unknown>; serverMessages: unknown }> {
  const { data } = await http.post<{ data: Record<string, unknown>; _server_messages?: unknown }>(
    resourceUrl(doctype),
    body,
  );
  return { doc: data.data, serverMessages: data._server_messages };
}

/**
 * Approve a lead order: convert the lead, raise the Sales Order, write back.
 *
 * The Sales Order asks to be **already approved**. The manager approving the
 * lead order is making exactly the decision they would make on a Sales Order,
 * and sending it back to their own queue would ask them to approve the same
 * order twice. Whether it stays approved is the server's to say since 3 Dec
 * 2026: `manna_sap_ready_on_approval` saves at `Pending Approval` an order the
 * order sync's PASS M would refuse — always, for a customer this conversion
 * has just made, until the office gives it a Manna Treads code. So SAP is
 * asked for the order only when it stayed approved, and otherwise the manager
 * is told, in the server's words, that it waits. The bodies are
 * `domain/leadConversion.ts`, pinned with the phone's by
 * `shared/fixtures/lead_conversion.json`.
 *
 * **Not atomic, and cannot be.** These are separate writes. They are ordered
 * so a failure leaves the least damage: everything that can refuse does so
 * before anything is made; the customer exists before anything points at it,
 * and is found again rather than made twice; the lead order is only marked
 * converted once the Sales Order is real. A partial run leaves an unlinked
 * Sales Order, which is visible and fixable; the reverse would leave a lead
 * order claiming an order that was never raised.
 */
async function approveLeadOrder(input: {
  leadOrderId: string;
  /** The approving user's own Sales Person: the rep when the lead order names none. */
  approverRep?: string;
  /** The approving user's own unit: the order's when its rep has none on record. */
  approverUnit?: string;
}): Promise<{
  customer: string;
  salesOrder: string;
  linkageStored: boolean;
  /** Saved short of approved: it waits in the manager's queue, not for SAP. */
  held: boolean;
  /** Why it waits, when held. */
  heldMessage?: string;
}> {
  // The whole document: its lines carry the per-family breakdown PASS M
  // needs, which `toLeadOrder` leaves behind.
  const lo = await getDoc<Record<string, unknown>>(DOCTYPE.leadOrder, input.leadOrderId);

  // Asked of the stored order, as the phone's `orderSignedOff` asks it: a
  // second approval raises a second Sales Order, and the screen that offered
  // it may be stale or open somewhere else.
  if (
    leadOrderApproved(str(lo[LEAD_ORDER_FIELD.status])) ||
    Number(lo[LEAD_ORDER_FIELD.ratesApproved]) === 1
  ) {
    throw new ApiError('This lead order is already approved. Refresh to see where it is now.', 409);
  }
  const leadId = str(lo[LEAD_ORDER_FIELD.lead]) ?? '';
  // Said plainly, as the phone says it: reading a Lead by a blank name gives
  // back nothing that tells the manager why.
  if (!isLinkSet(leadId)) {
    throw new ApiError(
      'Not approved - this lead order names no lead, so there is no one to make a customer of. ' +
        'Nothing was made.',
      412,
    );
  }

  const gaps = await checkLeadGaps(leadId);
  if (gaps.address || gaps.route) {
    const missing = [
      gaps.address ? 'address' : null,
      gaps.route ? 'sales route' : null,
    ].filter(Boolean);
    throw new ApiError(
      `This lead becomes a customer on approval and is invoiced from there, so it still needs: ${missing.join(', ')}.`,
      412,
    );
  }

  /*
   * The unit, before anything is made: an order with none is never PASS M's,
   * and PASS A would send it straight to Hi-Tech. A rep with no Sales Person
   * record has no unit; any other failure to read it refuses, rather than
   * quietly booking the rep's order into the approver's unit.
   */
  const rep = str(lo[LEAD_ORDER_FIELD.rep]);
  const namedRep = rep && isLinkSet(rep) ? rep : undefined;
  let repUnit: string | undefined;
  if (namedRep) {
    try {
      const person = await getDoc<Record<string, unknown>>(DOCTYPE.salesPerson, namedRep);
      repUnit = str(person[SALES_PERSON_FIELD.unit]);
    } catch (e) {
      if (toApiError(e).status !== 404) throw e;
    }
  }
  const unit = orderUnit(repUnit, input.approverUnit);
  if (!unit) {
    throw new ApiError(
      `Not approved - this order could not reach SAP: neither ${namedRep ?? 'the rep'} nor ` +
        "you belong to a unit. Nothing was made; ask the office to set the rep's unit, then " +
        'approve again.',
      412,
    );
  }

  // Built before the customer exists, so an order with nothing to raise is
  // refused while there is nothing to undo; the customer goes in once made.
  const order = salesOrderFromLeadOrder(
    lo,
    '',
    unit,
    input.approverRep,
    frappeToday(),
    frappeNow(),
  );
  if (!order) {
    throw new ApiError(
      'Not approved - no line on this lead order has both an item and a quantity, so there ' +
        'is no order to raise. Nothing was made.',
      412,
    );
  }

  /*
   * 1. The customer: the one this lead already became, else one with its
   * GSTIN, else a new one. Looked for first so a lead with two lead orders, or
   * an approval retried after a failure, does not become two customers — and
   * never by a blank GSTIN, which would match every unregistered shop.
   */
  const lead = await getDoc<Record<string, unknown>>(DOCTYPE.lead, leadId);
  const firstName = (rows: Record<string, unknown>[]) =>
    rows.length ? String(rows[0].name) : undefined;
  const findCustomer = (filters: Filter[]) =>
    listDocs<Record<string, unknown>>(DOCTYPE.customer, {
      fields: ['name'],
      filters,
      limit: 1,
    }).then(firstName);
  const tax = leadGstin(lead[LEAD_FIELD.gstin]);
  // `lead_name` is the Customer's link back to its Lead, which both apps set.
  let customerId = await findCustomer([['lead_name', '=', leadId]]);
  if (!customerId && tax) customerId = await findCustomer([[SALES_CUSTOMER_FIELD.gstin, '=', tax]]);
  if (!customerId) {
    // Mandatory, and a lead has none: the site's first leaf. When the groups
    // cannot be read the insert goes without, as the phone's does, and
    // ERPNext names what is missing.
    const group = await listDocs<Record<string, unknown>>(DOCTYPE.customerGroup, {
      fields: ['name'],
      filters: [['is_group', '=', 0]],
      orderBy: 'name asc',
      limit: 1,
    }).then(firstName, () => undefined);
    const created = await createDoc<Record<string, unknown>>(
      DOCTYPE.customer,
      customerFromLead(leadId, lead, input.approverRep, group),
    );
    customerId = String(created.name);
  }
  await updateDoc(DOCTYPE.lead, leadId, { [LEAD_FIELD.status]: 'Converted' });

  // 2. The Sales Order, and what the server made of it.
  const saved = await createDocWithMessages(DOCTYPE.salesOrder, { ...order, customer: customerId });
  const salesOrderId = String(saved.doc.name);
  const held = heldByServer(saved.doc[SALES_ORDER_FIELD.poStatus]);

  // Left approved, so it goes to SAP exactly as an approved order does — see
  // the same request in `decideOrder`. Without it, now that nothing syncs on a
  // timer, this order would sit unseen until somebody pressed Sync. A held
  // order is not approved, so there is nothing for SAP to take.
  if (!held) {
    void requestOrderSync().catch((e: unknown) => {
      console.warn('Converted, but could not ask SAP to pick it up — press Sync.', e);
    });
  }

  // 3. Write back to the lead order.
  await updateDoc(DOCTYPE.leadOrder, input.leadOrderId, {
    [LEAD_ORDER_FIELD.status]: LEAD_ORDER_STATUS.converted,
    [LEAD_ORDER_FIELD.salesOrder]: salesOrderId,
    [LEAD_ORDER_FIELD.approvalRemarks]:
      `Converted to customer ${customerId}, raised as ${salesOrderId}` +
      (held ? ', which waits for approval' : ''),
  });

  return {
    customer: customerId,
    salesOrder: salesOrderId,
    linkageStored: true,
    held,
    ...(held ? { heldMessage: heldMessage(saved.serverMessages) } : {}),
  };
}

/** Reject a lead order. No conversion, nothing else touched. */
async function rejectLeadOrder(leadOrderId: string): Promise<void> {
  await updateDoc(DOCTYPE.leadOrder, leadOrderId, {
    [LEAD_ORDER_FIELD.status]: LEAD_ORDER_STATUS.rejected,
  });
}

// ------------------------------------------------------ combined orders ---

async function listCombinedOrders(input: { from?: string; to?: string } = {}): Promise<
  CombinedOrder[]
> {
  const filters: Filter[] = [];
  if (input.from && input.to) {
    filters.push([COMBINED_ORDER_FIELD.weekStart, 'between', [input.from, input.to]]);
  }
  const rows = await listDocs<Record<string, unknown>>(DOCTYPE.combinedOrder, {
    fields: ['name', ...Object.values(COMBINED_ORDER_FIELD)],
    filters,
    orderBy: `${COMBINED_ORDER_FIELD.weekStart} desc`,
    limit: 0,
  }).catch(ifMissing<Record<string, unknown>[]>([], DOCTYPE.combinedOrder));

  return rows.map((r) => ({
    id: String(r.name),
    customer: str(r[COMBINED_ORDER_FIELD.customer]) ?? '',
    customerName:
      str(r[COMBINED_ORDER_FIELD.customerName]) ?? str(r[COMBINED_ORDER_FIELD.customer]) ?? '',
    weekStart: (str(r[COMBINED_ORDER_FIELD.weekStart]) ?? '').slice(0, 10),
    weekEnd: (str(r[COMBINED_ORDER_FIELD.weekEnd]) ?? '').slice(0, 10),
    status: str(r[COMBINED_ORDER_FIELD.status]) ?? '',
    orderCount: Number(r[COMBINED_ORDER_FIELD.orderCount]) || 0,
    total: Number(r[COMBINED_ORDER_FIELD.total]) || 0,
    groupedBy: str(r[COMBINED_ORDER_FIELD.groupedBy]),
  }));
}

// -------------------------------------------------------------- production ---

/** The stage track's fields for a production row. Picked one by one: no customer. */
function trackFieldsOf(r: Record<string, unknown>): ProductionOrderRow['track'] {
  const t = toTeamOrder(r);
  return {
    rep: t.rep,
    placedOn: t.placedOn,
    deliveryDate: t.deliveryDate,
    poStatus: t.poStatus,
    gmApprovedBy: t.gmApprovedBy,
    gmApprovedOn: t.gmApprovedOn,
    mtSalesOrder: t.mtSalesOrder,
    mtSyncError: t.mtSyncError,
    mtInvoice: t.mtInvoice,
    sapSalesOrder: t.sapSalesOrder,
    sapSalesOrderStatus: t.sapSalesOrderStatus,
    sapOrderStatus: t.sapOrderStatus,
    sapInvoice: t.sapInvoice,
    sapSyncError: t.sapSyncError,
  };
}

/** What the sync wrote back about the order, in `SapOrderState`'s shape. */
function sapOf(r: Record<string, unknown>): ProductionOrderRow['sap'] {
  return {
    salesOrder: str(r[SALES_ORDER_FIELD.sapSalesOrder]),
    salesOrderStatus: str(r[SALES_ORDER_FIELD.sapSalesOrderStatus]),
    invoice: str(r[SALES_ORDER_FIELD.sapInvoice]),
    invoiceDate: (str(r[SALES_ORDER_FIELD.sapInvoiceDate]) ?? '').slice(0, 10) || undefined,
    syncedAt: str(r[SALES_ORDER_FIELD.sapSyncedAt]),
    mtSalesOrder: notNull(str(r[SALES_ORDER_FIELD.mtSalesOrder])),
    mtInvoice: notNull(str(r[SALES_ORDER_FIELD.mtInvoice])),
    orderStatus: notNull(str(r[SALES_ORDER_FIELD.sapOrderStatus])),
  };
}

/**
 * The production queue: every APPROVED order, from the moment of approval
 * whether or not SAP has it yet (7 December 2026 — the user, earliest
 * delivery first; see `domain/productionQueue.ts`). ERPNext-cancelled
 * documents are left out. From 24 September 2026 until then it listed only
 * orders SAP had.
 *
 * `since` bounds the read to recently raised orders (13 weeks) so the queue
 * does not grow for ever. It is a coarse bound, a day either way does not
 * matter. The screen does the ordering; the read asks for delivery date
 * ascending only so a partial page is still the urgent end.
 *
 * The customer is read only to find the route, and dropped: production sees
 * the order and the rep, never the customer (26 Sep 2026 — see
 * `ProductionOrderRow`).
 */
async function listProductionQueue(
  unit?: string,
  since?: string,
): Promise<ProductionOrderRow[]> {
  const filters: Filter[] = [
    [SALES_ORDER_FIELD.poStatus, '=', PO_STATUS.approved],
    ['docstatus', '!=', 2],
  ];
  if (unit) filters.push([SALES_ORDER_FIELD.unit, '=', unit]);
  if (since) filters.push([SALES_ORDER_FIELD.placedOn, '>=', since]);

  const rows = await listDocs<Record<string, unknown>>(DOCTYPE.salesOrder, {
    fields: ['name', ...Object.values(SALES_ORDER_FIELD)],
    filters,
    orderBy: `${SALES_ORDER_FIELD.deliveryDate} asc`,
    limit: 0,
  }).catch(ifMissing<Record<string, unknown>[]>([], DOCTYPE.salesOrder));

  // One lookup for the whole queue rather than one per order.
  const parties = await listSalesCustomers().catch(() => []);
  const routeOf = new Map(parties.map((c) => [c.id, c.route]));

  return rows.map((r) => {
    const customer = str(r[SALES_ORDER_FIELD.customer]) ?? '';
    const route = routeOf.get(customer);
    return {
      id: String(r.name),
      /*
       * "No route set" is correct and must not be improved on. This used to
       * fall back to `territory`, and since every customer sits in the single
       * territory "India", the floor was shown "India (no route set)" — a
       * string that reads like a destination, sorts like one, and is nowhere
       * you can drive. A blank cannot be mistaken for an answer.
       */
      route: isLinkSet(route) ? (route as string) : 'No route set',
      rep: str(r[SALES_ORDER_FIELD.rep]) ?? '',
      unit: str(r[SALES_ORDER_FIELD.unit]),
      poStatus: str(r[SALES_ORDER_FIELD.poStatus]) ?? '',
      placedOn: (str(r[SALES_ORDER_FIELD.placedOn]) ?? '').slice(0, 10),
      deliveryDate: (str(r[SALES_ORDER_FIELD.deliveryDate]) ?? '').slice(0, 10) || undefined,
      originalDeliveryDate:
        (str(r[SALES_ORDER_FIELD.originalDeliveryDate]) ?? '').slice(0, 10) || undefined,
      total: Number(r[SALES_ORDER_FIELD.total]) || 0,
      productionStatus: str(r[SALES_ORDER_FIELD.productionStatus]),
      productionFinishDate:
        (str(r[SALES_ORDER_FIELD.productionFinishDate]) ?? '').slice(0, 10) || undefined,
      changedAfterApproval: Number(r[SALES_ORDER_FIELD.changedAfterApproval]) === 1,
      editCount: Number(r[SALES_ORDER_FIELD.editCount]) || 0,
      combinedOrder: str(r[SALES_ORDER_FIELD.combinedOrder]),
      sap: sapOf(r),
      track: trackFieldsOf(r),
    };
  });
}

/**
 * Lines already read for the plant screen, by `order|modified`. The screen
 * re-reads every minute; an order's lines are fetched again only when the
 * order itself has changed, so a quiet minute costs one list request.
 */
const plantLineCache = new Map<string, PlantLine[]>();

function toPlantLine(l: OrderLine): PlantLine {
  const unit = weightUnit(l.category);
  return {
    itemCode: l.itemCode,
    itemName: l.itemName,
    itemGroup: l.itemGroup,
    family: kindOf(l.category),
    // A line with loose belts holds them in `qty` as part of a roll, so its
    // whole rolls are `custom_rolls` alone.
    rolls: l.looseBelts > 0 ? l.rolls || null : rollCount({ rolls: l.rolls || l.qty, category: l.category }, l.totalWeight),
    looseBelts: l.looseBelts,
    packs: packsText({ rolls: l.rolls || l.qty, qty: l.qty, category: l.category }, l.totalWeight),
    weight: l.totalWeight,
    unit,
    packingNote: l.packingNote,
  };
}

/**
 * The plant screen (3 Dec 2026): every APPROVED order, from the moment of
 * approval whether or not SAP has it yet, with its lines. Bounded to orders
 * raised in the last 120 days; ERPNext-cancelled documents are left out.
 * Unlike the queue, the customer's name is kept: the plant screen shows it
 * (the user, 3 Dec 2026).
 */
async function listPlantBoard(unit?: string): Promise<PlantOrder[]> {
  const since = isoDate(addDays(serverNow(), -120));
  const filters: Filter[] = [
    [SALES_ORDER_FIELD.poStatus, '=', PO_STATUS.approved],
    ['docstatus', '!=', 2],
    [SALES_ORDER_FIELD.placedOn, '>=', since],
  ];
  if (unit) filters.push([SALES_ORDER_FIELD.unit, '=', unit]);
  return readOrdersWithLines(filters);
}

/**
 * Orders by Date (12 Dec 2026, the user: every order on a chosen day, and an
 * Excel sheet of them). Every order of the unit raised on `day`, or due on
 * it when `by` is 'delivery', whatever its status - the page shows the
 * status - with its lines. ERPNext-cancelled documents are left out.
 */
async function listOrdersForDay(
  day: string,
  by: 'placed' | 'delivery',
  unit?: string,
): Promise<PlantOrder[]> {
  const filters: Filter[] = [
    [by === 'delivery' ? SALES_ORDER_FIELD.deliveryDate : SALES_ORDER_FIELD.placedOn, '=', day],
    ['docstatus', '!=', 2],
  ];
  if (unit) filters.push([SALES_ORDER_FIELD.unit, '=', unit]);
  const orders = await readOrdersWithLines(filters);
  if (USE_MOCK) return orders;

  // When the manager and the GM approved each (the user, 19 Dec 2026). The
  // GM's is stamped on the order; the manager's only in its version trail,
  // read like the lines: per order, six at a time, again only once changed.
  const keyOf = (o: PlantOrder) => `${o.id}|${o.modified ?? ''}`;
  const missing = orders.filter((o) => !orderHistoryCache.has(keyOf(o)));
  for (let i = 0; i < missing.length; i += 6) {
    await Promise.all(
      missing.slice(i, i + 6).map(async (o) => {
        const history = await readOrderHistory(o.id).catch(() => null);
        if (history) orderHistoryCache.set(keyOf(o), history);
      }),
    );
  }
  return orders.map((o) => {
    const history = orderHistoryCache.get(keyOf(o));
    return {
      ...o,
      approvals: orderApprovals(o, history?.versions ?? null, (owner) => history?.names.get(owner) ?? ownerName(owner)),
    };
  });
}

/** What the item master says of a belt, for production's Excel sheet. */
export interface BeltFacts {
  /** 0 when the master has none: hot rubber, gum, solution, or not filled in. */
  beltsPerRoll: number;
  weightPerBelt: number | null;
}

/** Belts per roll and weight per belt for `codes`, by item code. */
async function listBeltFacts(codes: string[]): Promise<Map<string, BeltFacts>> {
  const rows = await listDocsIn<Record<string, unknown>>(DOCTYPE.item, 'name', codes, {
    fields: ['name', ITEM_FIELD.weightPerBelt, ITEM_FIELD.beltsPerRoll, ITEM_FIELD.weightPerRoll],
  });
  return new Map(
    rows.map((r) => [
      String(r.name),
      {
        beltsPerRoll: Number(r[ITEM_FIELD.beltsPerRoll]) || 0,
        weightPerBelt: weightPerBelt({
          storedWeightPerBelt: Number(r[ITEM_FIELD.weightPerBelt]),
          weightPerRoll: Number(r[ITEM_FIELD.weightPerRoll]),
          beltsPerRoll: Number(r[ITEM_FIELD.beltsPerRoll]),
        }),
      },
    ]),
  );
}

interface OrderHistory {
  versions: VersionEntry[];
  /** Login -> full name, from what ERPNext sends with the trail. */
  names: Map<string, string>;
}

/** Version trails already read, by `order|modified`. */
const orderHistoryCache = new Map<string, OrderHistory>();

/**
 * An order's recent version trail, through `get_docinfo` - what the Desk
 * form's timeline reads, so it needs only read access to the order (the
 * `Version` list itself is the System Manager's). ERPNext returns the most
 * recent few versions, newest first.
 */
async function readOrderHistory(id: string): Promise<OrderHistory> {
  const { data } = await http.get<{
    docinfo?: { versions?: unknown; user_info?: unknown };
    message?: { docinfo?: { versions?: unknown; user_info?: unknown } };
  }>(METHOD.getDocinfo, { params: { doctype: DOCTYPE.salesOrder, name: id } });
  const info = data.docinfo ?? data.message?.docinfo ?? {};
  const versions = (Array.isArray(info.versions) ? info.versions : []).map((v: Record<string, unknown>) => ({
    owner: String(v.owner ?? ''),
    creation: String(v.creation ?? ''),
    data: v.data,
  }));
  const names = new Map<string, string>();
  if (info.user_info && typeof info.user_info === 'object') {
    for (const [login, u] of Object.entries(info.user_info as Record<string, Record<string, unknown>>)) {
      const name = str(u?.fullname) ?? str(u?.full_name);
      if (name) names.set(login, name);
    }
  }
  return { versions, names };
}

/** Sales Orders matching `filters`, earliest delivery first, each with its lines. */
async function readOrdersWithLines(filters: Filter[]): Promise<PlantOrder[]> {
  const rows = await listDocs<Record<string, unknown>>(DOCTYPE.salesOrder, {
    fields: ['name', 'modified', 'creation', ...Object.values(SALES_ORDER_FIELD)],
    filters,
    orderBy: `${SALES_ORDER_FIELD.deliveryDate} asc`,
    limit: 0,
  });

  const parties = await listSalesCustomers().catch(() => []);
  const routeOf = new Map(parties.map((c) => [c.id, c.route]));

  // Lines for orders not read before, or changed since; six at a time.
  const keyOf = (r: Record<string, unknown>) => `${String(r.name)}|${String(r.modified ?? '')}`;
  const missing = rows.filter((r) => !plantLineCache.has(keyOf(r)));
  for (let i = 0; i < missing.length; i += 6) {
    await Promise.all(
      missing.slice(i, i + 6).map(async (r) => {
        try {
          const doc = await getDoc<Record<string, unknown>>(DOCTYPE.salesOrder, String(r.name));
          const items = Array.isArray(doc.items) ? (doc.items as Record<string, unknown>[]) : [];
          plantLineCache.set(keyOf(r), items.map(toOrderLine).map(toPlantLine));
        } catch {
          // Left out of the cache: the order shows "items not read" and is tried again next minute.
        }
      }),
    );
  }

  return rows.map((r) => {
    const customer = str(r[SALES_ORDER_FIELD.customer]) ?? '';
    const route = routeOf.get(customer);
    return {
      id: String(r.name),
      customerName: notNull(str(r[SALES_ORDER_FIELD.customerName])) ?? customer,
      rep: str(r[SALES_ORDER_FIELD.rep]) ?? '',
      route: isLinkSet(route) ? (route as string) : 'No route set',
      unit: str(r[SALES_ORDER_FIELD.unit]),
      placedOn: (str(r[SALES_ORDER_FIELD.placedOn]) ?? '').slice(0, 10),
      placedAt: notNull(str(r.creation)),
      deliveryDate: (str(r[SALES_ORDER_FIELD.deliveryDate]) ?? '').slice(0, 10) || undefined,
      poStatus: str(r[SALES_ORDER_FIELD.poStatus]) ?? '',
      mtSalesOrder: notNull(str(r[SALES_ORDER_FIELD.mtSalesOrder])),
      sapSalesOrder: notNull(str(r[SALES_ORDER_FIELD.sapSalesOrder])),
      sapSalesOrderStatus: notNull(str(r[SALES_ORDER_FIELD.sapSalesOrderStatus])),
      sapOrderStatus: notNull(str(r[SALES_ORDER_FIELD.sapOrderStatus])),
      sapInvoice: notNull(str(r[SALES_ORDER_FIELD.sapInvoice])),
      mtInvoice: notNull(str(r[SALES_ORDER_FIELD.mtInvoice])),
      sapSyncError: notNull(str(r[SALES_ORDER_FIELD.sapSyncError])),
      mtSyncError: notNull(str(r[SALES_ORDER_FIELD.mtSyncError])),
      changedAfterApproval: Number(r[SALES_ORDER_FIELD.changedAfterApproval]) === 1,
      gmApprovedBy: notNull(str(r[SALES_ORDER_FIELD.gmApprovedBy])),
      gmApprovedOn: notNull(str(r[SALES_ORDER_FIELD.gmApprovedOn])),
      modified: notNull(str(r.modified)),
      lines: plantLineCache.get(keyOf(r)) ?? null,
    };
  });
}

/** One order for the floor: its lines, route and rep — the customer read for the route only, and dropped. */
async function getOrderForProduction(
  id: string,
): Promise<ProductionOrderRow & { lines: OrderLine[] }> {
  const doc = await getDoc<Record<string, unknown>>(DOCTYPE.salesOrder, id);
  const customer = str(doc[SALES_ORDER_FIELD.customer]) ?? '';
  const parties = await listSalesCustomers().catch(() => []);
  const route = parties.find((c) => c.id === customer)?.route;

  const items = Array.isArray(doc.items) ? (doc.items as Record<string, unknown>[]) : [];
  return {
    id: String(doc.name),
    route: isLinkSet(route) ? (route as string) : 'No route set',
    rep: str(doc[SALES_ORDER_FIELD.rep]) ?? '',
    unit: str(doc[SALES_ORDER_FIELD.unit]),
    poStatus: str(doc[SALES_ORDER_FIELD.poStatus]) ?? '',
    placedOn: (str(doc[SALES_ORDER_FIELD.placedOn]) ?? '').slice(0, 10),
    deliveryDate: (str(doc[SALES_ORDER_FIELD.deliveryDate]) ?? '').slice(0, 10) || undefined,
    originalDeliveryDate:
      (str(doc[SALES_ORDER_FIELD.originalDeliveryDate]) ?? '').slice(0, 10) || undefined,
    total: Number(doc[SALES_ORDER_FIELD.total]) || 0,
    productionStatus: str(doc[SALES_ORDER_FIELD.productionStatus]),
    productionFinishDate:
      (str(doc[SALES_ORDER_FIELD.productionFinishDate]) ?? '').slice(0, 10) || undefined,
    changedAfterApproval: Number(doc[SALES_ORDER_FIELD.changedAfterApproval]) === 1,
    editCount: Number(doc[SALES_ORDER_FIELD.editCount]) || 0,
    combinedOrder: str(doc[SALES_ORDER_FIELD.combinedOrder]),
    sap: sapOf(doc),
    track: trackFieldsOf(doc),
    lines: items.map(toOrderLine),
  };
}

/**
 * Move an order's delivery date.
 *
 * Writes `delivery_date`, and captures the previous value into
 * `custom_original_delivery_date` **the first time only**. Without that
 * capture the new date is just a number and nobody — including whoever moved
 * it — can see that it moved, or from what. Overwriting it on a second move
 * would lose what the customer actually asked for.
 *
 * `custom_order_placed_at` is deliberately never sent: the moment the order
 * was raised is not production's to move, and every deadline measures from it.
 */
async function moveDeliveryDate(input: {
  orderId: string;
  date: string;
}): Promise<ProductionOrderRow & { lines: OrderLine[] }> {
  const doc = await getDoc<Record<string, unknown>>(DOCTYPE.salesOrder, input.orderId);
  const current = (str(doc[SALES_ORDER_FIELD.deliveryDate]) ?? '').slice(0, 10);
  const alreadyCaptured = isLinkSet(str(doc[SALES_ORDER_FIELD.originalDeliveryDate]));

  const body: Record<string, unknown> = { [SALES_ORDER_FIELD.deliveryDate]: input.date };
  if (!alreadyCaptured && current) {
    body[SALES_ORDER_FIELD.originalDeliveryDate] = current;
  }

  await updateDoc(DOCTYPE.salesOrder, input.orderId, body);
  return getOrderForProduction(input.orderId);
}

/** Clear the "edited after approval" flag once the floor has taken it in. */
async function acknowledgeProductionChange(orderId: string): Promise<void> {
  await updateDoc(DOCTYPE.salesOrder, orderId, {
    [SALES_ORDER_FIELD.changedAfterApproval]: 0,
  });
}

// --------------------------------------------------------- dispatch planning ---
//
// Replaces the old, single-click "pick Dispatched off the stage dropdown."
// A line only reaches the Dispatched *stage* — and only then affects the
// order's Ready/Dispatched rollup — once its cumulative dispatched quantity
// covers the full ordered amount, however many separate Manna Dispatch
// documents it took to get there. Partial dispatch is purely additive and
// informational until then.

/** Adapts a live `OrderLine` into the raw-field shape `domain/dispatch.ts` reads. */
function dispatchShapeOf(l: OrderLine): Record<string, unknown> {
  return {
    [SALES_ORDER_ITEM_FIELD.rolls]: l.rolls,
    [SALES_ORDER_ITEM_FIELD.looseBelts]: l.looseBelts,
    [SALES_ORDER_ITEM_FIELD.dispatchedRolls]: l.dispatchedRolls,
    [SALES_ORDER_ITEM_FIELD.dispatchedLooseBelts]: l.dispatchedLooseBelts,
  };
}

/**
 * Order lines still owed some quantity, across every Ready order in a unit —
 * what the manager picks from to build a dispatch. Customer never present
 * (see `ProductionOrderRow`); same rule `listProductionQueue` already
 * enforces: a line still needs to reach Ready before there is anything to plan
 * around it.
 */
async function listDispatchableLines(unit?: string): Promise<DispatchableLine[]> {
  const queue = await listProductionQueue(unit);
  const ready = queue.filter((o) => o.productionStatus === PRODUCTION_STATUS.ready);

  const out: DispatchableLine[] = [];
  for (const row of ready) {
    const order = await getOrderForProduction(row.id);
    for (const l of order.lines) {
      const left = remainingToDispatch(dispatchShapeOf(l));
      if (left.rolls <= 0 && left.looseBelts <= 0) continue;
      out.push({
        salesOrder: order.id,
        salesOrderItem: l.id,
        itemCode: l.itemCode,
        itemName: l.itemName,
        route: order.route,
        rep: order.rep,
        remainingRolls: left.rolls,
        remainingLooseBelts: left.looseBelts,
      });
    }
  }
  return out;
}

/**
 * Turn a raw `Manna Dispatch` doc into what the planning screen needs.
 *
 * Route and item name are resolved by re-reading the orders it references,
 * never trusted from anything stored on the dispatch item itself — a name
 * copied onto a child row at planning time goes stale the moment the source
 * is renamed, and the van would be loaded against it.
 */
async function toDispatch(doc: Record<string, unknown>): Promise<Dispatch> {
  const items = Array.isArray(doc[DISPATCH_FIELD.items])
    ? (doc[DISPATCH_FIELD.items] as Record<string, unknown>[])
    : [];

  const orderIds = [...new Set(items.map((it) => str(it[DISPATCH_ITEM_FIELD.salesOrder]) ?? ''))].filter(
    Boolean,
  );
  const orders = new Map<string, Awaited<ReturnType<typeof getOrderForProduction>>>();
  for (const id of orderIds) {
    orders.set(id, await getOrderForProduction(id));
  }

  const lines: DispatchLine[] = items.map((it) => {
    const salesOrder = str(it[DISPATCH_ITEM_FIELD.salesOrder]) ?? '';
    const salesOrderItem = str(it[DISPATCH_ITEM_FIELD.salesOrderItem]) ?? '';
    const order = orders.get(salesOrder);
    const line = order?.lines.find((l) => l.id === salesOrderItem);
    const itemCode = str(it[DISPATCH_ITEM_FIELD.itemCode]) ?? line?.itemCode ?? '';
    return {
      salesOrder,
      salesOrderItem,
      itemCode,
      itemName: line?.itemName ?? itemCode,
      route: order?.route ?? 'No route set',
      plannedRolls: Number(it[DISPATCH_ITEM_FIELD.plannedRolls]) || 0,
      plannedLooseBelts: Number(it[DISPATCH_ITEM_FIELD.plannedLooseBelts]) || 0,
      dispatchedRolls: Number(it[DISPATCH_ITEM_FIELD.dispatchedRolls]) || 0,
      dispatchedLooseBelts: Number(it[DISPATCH_ITEM_FIELD.dispatchedLooseBelts]) || 0,
      shortfallReason: str(it[DISPATCH_ITEM_FIELD.shortfallReason]),
    };
  });

  return {
    id: String(doc.name),
    vehicle: str(doc[DISPATCH_FIELD.vehicle]) ?? '',
    dispatchDate: str(doc[DISPATCH_FIELD.dispatchDate]),
    unit: str(doc[DISPATCH_FIELD.unit]),
    status: str(doc[DISPATCH_FIELD.status]) ?? DISPATCH_STATUS.draft,
    lines,
  };
}

/** Drafts a manager can resume — `status = Draft`, most recent first. */
async function listDispatchDrafts(unit?: string): Promise<Dispatch[]> {
  const filters: Filter[] = [[DISPATCH_FIELD.status, '=', DISPATCH_STATUS.draft]];
  if (unit) filters.push([DISPATCH_FIELD.unit, '=', unit]);
  const rows = await listDocs<Record<string, unknown>>(DOCTYPE.dispatch, {
    fields: ['name'],
    filters,
    orderBy: 'creation desc',
    limit: 0,
  }).catch(ifMissing<Record<string, unknown>[]>([], DOCTYPE.dispatch));

  // The list endpoint never expands child tables, so each draft is re-read
  // whole — the same reason `getOrderForProduction` exists alongside
  // `listProductionQueue`.
  const full = await Promise.all(
    rows.map((r) => getDoc<Record<string, unknown>>(DOCTYPE.dispatch, String(r.name))),
  );
  return Promise.all(full.map(toDispatch));
}

async function getDispatch(id: string): Promise<Dispatch> {
  return toDispatch(await getDoc<Record<string, unknown>>(DOCTYPE.dispatch, id));
}

export interface SaveDispatchDraftInput {
  /** Omit to create a new draft. */
  id?: string;
  vehicle: string;
  dispatchDate?: string;
  unit?: string;
  lines: Array<{
    salesOrder: string;
    salesOrderItem: string;
    itemCode: string;
    plannedRolls: number;
    plannedLooseBelts: number;
  }>;
  user: User;
}

/**
 * Create or overwrite a Draft. Every add/remove/quantity/vehicle/date change
 * on the planning screen calls this — the whole line list is always written
 * back, the same read-mutate-write convention the order-line writers use for
 * order items — so a draft is persisted to ERPNext on every edit rather than
 * living only in the browser tab, and survives a refresh from the Draft tab.
 */
async function saveDispatchDraft(input: SaveDispatchDraftInput): Promise<Dispatch> {
  const items = input.lines.map((l) => ({
    [DISPATCH_ITEM_FIELD.salesOrder]: l.salesOrder,
    [DISPATCH_ITEM_FIELD.salesOrderItem]: l.salesOrderItem,
    [DISPATCH_ITEM_FIELD.itemCode]: l.itemCode,
    [DISPATCH_ITEM_FIELD.plannedRolls]: l.plannedRolls,
    [DISPATCH_ITEM_FIELD.plannedLooseBelts]: l.plannedLooseBelts,
  }));

  const body: Record<string, unknown> = {
    [DISPATCH_FIELD.vehicle]: input.vehicle,
    [DISPATCH_FIELD.dispatchDate]: input.dispatchDate,
    [DISPATCH_FIELD.unit]: input.unit,
    [DISPATCH_FIELD.items]: items,
  };

  let id = input.id;
  if (id) {
    await updateDoc(DOCTYPE.dispatch, id, body);
  } else {
    const created = await createDoc<Record<string, unknown>>(DOCTYPE.dispatch, {
      ...body,
      [DISPATCH_FIELD.status]: DISPATCH_STATUS.draft,
      [DISPATCH_FIELD.createdBy]: input.user.name,
      [DISPATCH_FIELD.createdOn]: frappeNow(),
    });
    id = String(created.name);
  }
  return getDispatch(id);
}

export interface FinalizeDispatchLine {
  salesOrder: string;
  salesOrderItem: string;
  itemCode: string;
  dispatchedRolls: number;
  dispatchedLooseBelts: number;
  shortfallReason?: string;
}

export interface FinalizeDispatchInput {
  id: string;
  lines: FinalizeDispatchLine[];
  user: User;
}

/**
 * Throw away a dispatch that is not going to be sent.
 *
 * Planning has two endings, dispatched or abandoned, and abandoning has to
 * DELETE the document rather than leave it sitting at Draft. A draft still
 * owns its lines — `stagedElsewhere` on the planning screen subtracts them
 * from what anyone else is allowed to add — so one left behind quietly makes
 * stock unplannable that no van is ever coming to collect.
 *
 * A dispatch that has already gone out is refused. That record is the fact
 * that a vehicle left the yard, and deleting it would strand the quantities
 * already added to each Sales Order Item's dispatched totals.
 */
async function discardDispatch(id: string): Promise<void> {
  const doc = await getDoc<Record<string, unknown>>(DOCTYPE.dispatch, id);
  if (str(doc[DISPATCH_FIELD.status]) === DISPATCH_STATUS.dispatched) {
    throw new Error('That dispatch has already gone out, so it cannot be cancelled.');
  }
  await deleteDoc(DOCTYPE.dispatch, id);
}

/**
 * Fold a dispatch's finished orders into one `Combined Order` per customer.
 *
 * This replaced "Close the week" on 20 Aug 2026. A week was never a thing the
 * customer received; a van is. Two of a customer's orders arriving together
 * are one delivery to them, and that is what their rep should be able to name.
 *
 * **Only orders this dispatch FINISHED are grouped.** A part-loaded order —
 * seven of ten rolls now, three on the next van — is deliberately left alone
 * until the dispatch that clears the remainder, and joins that one's group
 * instead. `Sales Order.custom_combined_order` holds a single link, so an
 * order carried by two dispatches could otherwise only point at one of them,
 * and whichever wrote second would silently move it out of a group whose
 * count and total then said something untrue.
 *
 * **Two or more, or nothing.** One order is not a combination; grouping it
 * alone would give the rep a second identifier for a thing that already had
 * one, and the old weekly close made exactly those pointless groups of one.
 *
 * **Never unwound.** Members are pointed at the group one at a time, and if
 * one write fails the header is corrected down to the members that actually
 * landed rather than the group being deleted — deleting it would strand any
 * order already pointing at it.
 */
async function combineDispatchedOrders(
  dispatchId: string,
  touched: CombinableOrder[],
  groupedBy?: string,
): Promise<void> {
  const totalOf = new Map(touched.map((o) => [o.id, o.total]));


  /*
   * Every order the van touched goes in; which of them group is the rule's
   * decision, not this function's. Pinned by
   * `shared/fixtures/combined_order.json` and settled without a network, so
   * the live path and the tests cannot come to different answers.
   */
  const plan = planCombinedOrders(touched);

  for (const group of plan) {
    const combined = await createDoc<Record<string, unknown>>(DOCTYPE.combinedOrder, {
      [COMBINED_ORDER_FIELD.customer]: group.customer,
      [COMBINED_ORDER_FIELD.dispatch]: dispatchId,
      // Made at the moment the van is sent, so it is never anything else.
      [COMBINED_ORDER_FIELD.status]: COMBINED_ORDER_STATUS.dispatched,
      [COMBINED_ORDER_FIELD.orderCount]: group.orders.length,
      [COMBINED_ORDER_FIELD.total]: group.total,
      // Usually absent: whoever sends a van is rarely a Sales Person. Omitted
      // rather than sent empty, so Frappe does not validate a Link against ''.
      ...(groupedBy ? { [COMBINED_ORDER_FIELD.groupedBy]: groupedBy } : {}),
    });

    const members: string[] = [];
    for (const id of group.orders) {
      try {
        await updateDoc(DOCTYPE.salesOrder, id, {
          [SALES_ORDER_FIELD.combinedOrder]: String(combined.name),
        });
        members.push(id);
      } catch {
        // Left out of the group, and out of its totals below.
      }
    }

    if (members.length !== group.orders.length) {
      await updateDoc(DOCTYPE.combinedOrder, String(combined.name), {
        [COMBINED_ORDER_FIELD.orderCount]: members.length,
        [COMBINED_ORDER_FIELD.total]: round2(
          members.reduce((s, id) => s + (totalOf.get(id) ?? 0), 0),
        ),
      });
    }
  }
}

/**
 * Lock a Draft. What actually left is captured per line here — defaulting to
 * planned in the UI, editable down at this last moment — added to each Sales
 * Order Item's running total, and the order's own status recomputed exactly
 * as the stage picker (removed 25 Sep 2026) used to — with `rollUp`.
 *
 * Refuses a line whose remaining quantity (re-derived from a **freshly**
 * fetched order, never the draft's possibly-stale planned number) cannot
 * cover what this dispatch claims — the only guard against two Drafts
 * racing for the same remainder; see the plan's "known accepted tradeoff".
 * Also refuses any line whose order was cancelled since the draft was built.
 */
async function finalizeDispatch(input: FinalizeDispatchInput): Promise<Dispatch> {
  const bySalesOrder = new Map<string, FinalizeDispatchLine[]>();
  for (const l of input.lines) {
    const bucket = bySalesOrder.get(l.salesOrder) ?? [];
    bucket.push(l);
    bySalesOrder.set(l.salesOrder, bucket);
  }

  // Every order this van touched, with the two facts the grouping rule turns
  // on. It decides which of them combine; see `combineDispatchedOrders`.
  const touched: CombinableOrder[] = [];

  for (const [orderId, lines] of bySalesOrder) {
    const doc = await getDoc<Record<string, unknown>>(DOCTYPE.salesOrder, orderId);
    if (Number(doc.docstatus) === 2) {
      throw new Error(
        `${orderId} was cancelled after this draft was built — nothing on it can be dispatched.`,
      );
    }
    const items = Array.isArray(doc.items) ? (doc.items as Record<string, unknown>[]) : [];

    const nextItems = items.map((row) => {
      const line = lines.find((l) => l.salesOrderItem === String(row.name));
      if (!line) return row;

      const left = remainingToDispatch(row);
      if (line.dispatchedRolls > left.rolls || line.dispatchedLooseBelts > left.looseBelts) {
        throw new Error(
          `Only ${left.rolls} roll(s) / ${left.looseBelts} belt(s) remain on ${line.itemCode} — ` +
            `someone else dispatched the rest since this draft was built.`,
        );
      }

      const newDispatchedRolls =
        (Number(row[SALES_ORDER_ITEM_FIELD.dispatchedRolls]) || 0) + line.dispatchedRolls;
      const newDispatchedBelts =
        (Number(row[SALES_ORDER_ITEM_FIELD.dispatchedLooseBelts]) || 0) + line.dispatchedLooseBelts;
      const done = isFullyDispatched({
        ...row,
        [SALES_ORDER_ITEM_FIELD.dispatchedRolls]: newDispatchedRolls,
        [SALES_ORDER_ITEM_FIELD.dispatchedLooseBelts]: newDispatchedBelts,
      });

      const next: Record<string, unknown> = {
        ...row,
        [SALES_ORDER_ITEM_FIELD.dispatchedRolls]: newDispatchedRolls,
        [SALES_ORDER_ITEM_FIELD.dispatchedLooseBelts]: newDispatchedBelts,
        [SALES_ORDER_ITEM_FIELD.dispatchShortReason]: done ? '' : line.shortfallReason ?? '',
      };
      if (done) {
        // The line reaches the terminal stage. This used to work out which
        // *half* of a split line had gone — the part off a shelf reservation,
        // or the part made — and stamp each separately. A line has one half
        // now, so there is one stage to write.
        next[SALES_ORDER_ITEM_FIELD.productionStage] = DISPATCHED;
      }
      return next;
    });

    const status = rollUp(
      nextItems.map((l) => ({
        category: str(l[SALES_ORDER_ITEM_FIELD.category]),
        fulfilmentMode: str(l[SALES_ORDER_ITEM_FIELD.fulfilmentMode]),
        productionStage: str(l[SALES_ORDER_ITEM_FIELD.productionStage]),
      })),
    );

    await updateDoc(DOCTYPE.salesOrder, orderId, {
      items: nextItems,
      [SALES_ORDER_FIELD.productionStatus]: status,
    });

    /*
     * `rollUp` returns Dispatched only when every line on the order has
     * reached the terminal stage, which is exactly "this van finished it" —
     * the fact the grouping rule needs, and one this loop has already
     * computed for the Sales Order write above.
     */
    touched.push({
      id: orderId,
      customer: str(doc[SALES_ORDER_FIELD.customer]),
      total: Number(doc[SALES_ORDER_FIELD.total]) || 0,
      complete: status === PRODUCTION_STATUS.dispatched,
      alreadyCombined: isLinkSet(str(doc[SALES_ORDER_FIELD.combinedOrder])),
    });
  }

  /*
   * A best-effort flip of the matching `Manna Production Order` to Dispatched
   * ran here — flow B of shared/PRODUCTION_FLOWS.md, so a run raised against
   * one order did not sit stale once the goods went out.
   *
   * Removed 17 September 2026 with the doctype. It had been a no-op in
   * practice — zero rows on the live site — and production against an order is
   * tracked on the order's own line now, from the SAP production order the
   * sync pulls back.
   */


  // Lock the Manna Dispatch itself: capture what actually went per line.
  const dispatchDoc = await getDoc<Record<string, unknown>>(DOCTYPE.dispatch, input.id);
  const items = Array.isArray(dispatchDoc[DISPATCH_FIELD.items])
    ? (dispatchDoc[DISPATCH_FIELD.items] as Record<string, unknown>[])
    : [];
  const nextDispatchItems = items.map((it) => {
    const line = input.lines.find((l) => l.salesOrderItem === str(it[DISPATCH_ITEM_FIELD.salesOrderItem]));
    if (!line) return it;
    return {
      ...it,
      [DISPATCH_ITEM_FIELD.dispatchedRolls]: line.dispatchedRolls,
      [DISPATCH_ITEM_FIELD.dispatchedLooseBelts]: line.dispatchedLooseBelts,
      [DISPATCH_ITEM_FIELD.shortfallReason]: line.shortfallReason ?? '',
    };
  });

  await updateDoc(DOCTYPE.dispatch, input.id, {
    [DISPATCH_FIELD.items]: nextDispatchItems,
    [DISPATCH_FIELD.status]: DISPATCH_STATUS.dispatched,
    [DISPATCH_FIELD.dispatchedBy]: input.user.name,
    [DISPATCH_FIELD.dispatchedAt]: frappeNow(),
  });

  /*
   * Last, and deliberately after the dispatch is locked. The van has gone
   * either way; combining is bookkeeping on top of that fact, and doing it
   * first would leave a group pointing at a dispatch that then failed to
   * close. Running it again is safe — orders already grouped are skipped.
   */
  await combineDispatchedOrders(input.id, touched, input.user.salesPerson);

  return getDispatch(input.id);
}

// ===========================================================================
// TRIPS, EXPENSES AND ODOMETER VERIFICATION
// ===========================================================================

/** Per-km rates. A Single, so it is fetched by name, never listed. */
async function getTripRates(): Promise<TripRates> {
  const doc = await getDoc<Record<string, unknown>>(
    DOCTYPE.tripRateSettings,
    DOCTYPE.tripRateSettings,
  ).catch(() => null);
  if (!doc) return RATE_FALLBACK;
  const n = (k: string) => Number(doc[k]) || 0;
  return {
    ownCar: n(TRIP_RATE_FIELD.ownCar),
    ownBike: n(TRIP_RATE_FIELD.ownBike),
    companyCar: n(TRIP_RATE_FIELD.companyCar),
    companyBike: n(TRIP_RATE_FIELD.companyBike),
    mixed: n(TRIP_RATE_FIELD.mixed),
  };
}

function toLeg(r: Record<string, unknown>): TripLeg {
  const n = (k: string) => Number(r[k]) || 0;
  return {
    id: String(r.name),
    mode: str(r[TRIP_LEG_FIELD.mode]) ?? '',
    vehicleNo: str(r[TRIP_LEG_FIELD.vehicleNo]),
    hasOdometer: Number(r[TRIP_LEG_FIELD.hasOdometer]) === 1,
    startOdometer: n(TRIP_LEG_FIELD.startOdometer),
    endOdometer: n(TRIP_LEG_FIELD.endOdometer),
    distanceKm: n(TRIP_LEG_FIELD.distanceKm),
    startOdometerPhoto: str(r[TRIP_LEG_FIELD.startOdometerPhoto]),
    endOdometerPhoto: str(r[TRIP_LEG_FIELD.endOdometerPhoto]),
    notVerified: Number(r[TRIP_LEG_FIELD.notVerified]) === 1,
    actualStartOdometer: n(TRIP_LEG_FIELD.actualStartOdometer),
    actualEndOdometer: n(TRIP_LEG_FIELD.actualEndOdometer),
    claimedAmount: n(TRIP_LEG_FIELD.claimedAmount),
    approvedAmount: n(TRIP_LEG_FIELD.approvedAmount),
    status: str(r[TRIP_LEG_FIELD.status]),
    remarks: str(r[TRIP_LEG_FIELD.remarks]),
  };
}

function toTripExpense(r: Record<string, unknown>): TripExpense {
  return {
    id: String(r.name),
    category: str(r[TRIP_EXPENSE_FIELD.category]) ?? '',
    expenseName: str(r[TRIP_EXPENSE_FIELD.expenseName]),
    amount: Number(r[TRIP_EXPENSE_FIELD.amount]) || 0,
    // Undefined when common. `expenseOwner` is what decides that, because an
    // unset Link comes back as null, '' or the string 'null'.
    forPerson: expenseOwner(r) ?? undefined,
    approvedAmount: Number(r[TRIP_EXPENSE_FIELD.approvedAmount]) || 0,
    hasBill: Number(r[TRIP_EXPENSE_FIELD.hasBill]) === 1,
    billPhoto: str(r[TRIP_EXPENSE_FIELD.billPhoto]),
    status: str(r[TRIP_EXPENSE_FIELD.status]),
    remarks: str(r[TRIP_EXPENSE_FIELD.remarks]),
  };
}

function toTrip(r: Record<string, unknown>): Trip {
  const legs = Array.isArray(r.legs) ? (r.legs as Record<string, unknown>[]).map(toLeg) : [];
  const expenses = Array.isArray(r.expenses)
    ? (r.expenses as Record<string, unknown>[]).map(toTripExpense)
    : [];
  return {
    id: String(r.name),
    person: str(r[TRIP_FIELD.person]) ?? '',
    date: (str(r[TRIP_FIELD.date]) ?? '').slice(0, 10),
    startTime: str(r[TRIP_FIELD.startTime]),
    endTime: str(r[TRIP_FIELD.endTime]),
    primaryMode: str(r[TRIP_FIELD.primaryMode]) ?? '',
    costBasis: str(r[TRIP_FIELD.costBasis]),
    distanceKm: Number(r[TRIP_FIELD.distanceKm]) || 0,
    estimatedCost: Number(r[TRIP_FIELD.estimatedCost]) || 0,
    totalExpenses: Number(r[TRIP_FIELD.totalExpenses]) || 0,
    status: str(r[TRIP_FIELD.status]) ?? '',
    expenseStatus: str(r[TRIP_FIELD.expenseStatus]),
    purpose: str(r[TRIP_FIELD.purpose]),
    taggedReps: parseTagged(str(r[TRIP_FIELD.taggedCsv])),
    legs,
    expenses,
  };
}

/**
 * Trips in a date range, with their child tables.
 *
 * A list query cannot return child tables, so this lists the names in range
 * and then fetches each document. Bounded by the range rather than paginated:
 * a month is a few dozen trips, and the caller always wants the whole month.
 */
async function listTrips(fromIso: string, toIso: string): Promise<Trip[]> {
  const rows = await listDocs<{ name: string }>(DOCTYPE.trip, {
    fields: ['name'],
    filters: [
      [TRIP_FIELD.date, '>=', fromIso],
      [TRIP_FIELD.date, '<=', toIso],
    ],
    orderBy: `${TRIP_FIELD.date} asc`,
    limit: 0,
  }).catch(ifMissing<{ name: string }[]>([], DOCTYPE.trip));

  const docs = await Promise.all(
    rows.map((r) =>
      getDoc<Record<string, unknown>>(DOCTYPE.trip, r.name).catch(() => null),
    ),
  );
  return docs.filter(Boolean).map((d) => toTrip(d as Record<string, unknown>));
}

/** One trip with its child tables, for the detail view. */
async function getTrip(tripId: string): Promise<Trip> {
  const doc = await getDoc<Record<string, unknown>>(DOCTYPE.trip, tripId);
  return toTrip(doc);
}

/**
 * Everywhere a trip is known to have been, in time order.
 *
 * Assembled from three sources because no single one is a track:
 *
 *   - the trip's own `start_*`/`end_*` fixes — where the rep punched in and out,
 *   - the `Sales Visit` rows against the trip, resolved to the verified
 *     coordinates of the customer or lead they name,
 *   - any `gps_points` samples, plotted but never joined into the route.
 *
 * The visits are the substance. `Trip.gps_points` sounds like a breadcrumb
 * trail and is not: TRP-00250 claims 179 km and holds one point.
 *
 * Coordinates come from the **verified** fields first. Those are what a
 * manager signed off and what the 2 km punch-in check measures against; the
 * captured pair is whatever the phone reported and may never have been looked
 * at.
 */
async function getTripTrack(tripId: string): Promise<TripTrack> {
  const [doc, visits] = await Promise.all([
    getDoc<Record<string, unknown>>(DOCTYPE.trip, tripId),
    listVisitsForTrip(tripId),
  ]);

  const wantCustomers = [...new Set(visits.map((v) => v.customerId).filter(Boolean))] as string[];
  const wantLeads = [...new Set(visits.map((v) => v.leadId).filter(Boolean))] as string[];

  const [customers, leads] = await Promise.all([
    wantCustomers.length
      ? listDocs<Record<string, unknown>>(DOCTYPE.customer, {
          fields: ['name', ...Object.values(SALES_CUSTOMER_FIELD)],
          filters: [['name', 'in', wantCustomers]],
          limit: 0,
        }).catch(() => [] as Record<string, unknown>[])
      : Promise.resolve([] as Record<string, unknown>[]),
    wantLeads.length
      ? listDocs<Record<string, unknown>>(DOCTYPE.lead, {
          fields: ['name', ...Object.values(LEAD_FIELD)],
          filters: [['name', 'in', wantLeads]],
          limit: 0,
        }).catch(() => [] as Record<string, unknown>[])
      : Promise.resolve([] as Record<string, unknown>[]),
  ]);

  /** Verified coordinates win; the captured pair is the fallback. */
  const place = (
    r: Record<string, unknown>,
    f: { verifiedLatitude: string; verifiedLongitude: string; latitude: string; longitude: string },
  ) => {
    const vLat = Number(r[f.verifiedLatitude]);
    const vLng = Number(r[f.verifiedLongitude]);
    if (Number.isFinite(vLat) && Number.isFinite(vLng) && (vLat !== 0 || vLng !== 0)) {
      return { latitude: vLat, longitude: vLng };
    }
    const lat = Number(r[f.latitude]);
    const lng = Number(r[f.longitude]);
    return { latitude: lat, longitude: lng };
  };

  const byCustomer = new Map(
    customers.map((c) => [
      String(c.name),
      {
        name: str(c[SALES_CUSTOMER_FIELD.customerName]) ?? String(c.name),
        area: areaOf({ route: str(c[SALES_CUSTOMER_FIELD.route]) }),
        ...place(c, SALES_CUSTOMER_FIELD as never),
      },
    ]),
  );
  const byLead = new Map(
    leads.map((l) => [
      String(l.name),
      {
        name: str(l[LEAD_FIELD.leadName]) ?? String(l.name),
        area: areaOf({
          city: str(l[LEAD_FIELD.city]),
          address: str(l[LEAD_FIELD.address]),
          route: str(l[LEAD_FIELD.route]),
        }),
        ...place(l, LEAD_FIELD as never),
      },
    ]),
  );

  const stops = visits.map((visit) => {
    const found = visit.customerId
      ? byCustomer.get(visit.customerId)
      : visit.leadId
        ? byLead.get(visit.leadId)
        : undefined;
    return {
      visit,
      name: found?.name ?? visit.customerId ?? visit.leadId ?? 'Unknown party',
      area: found?.area,
      place: found ? { latitude: found.latitude, longitude: found.longitude } : undefined,
    };
  });

  const gps = Array.isArray(doc.gps_points) ? (doc.gps_points as Record<string, unknown>[]) : [];

  return {
    trip: toTrip(doc),
    start: {
      latitude: Number(doc.start_latitude) || 0,
      longitude: Number(doc.start_longitude) || 0,
      at: str(doc.start_time),
    },
    end: {
      latitude: Number(doc.end_latitude) || 0,
      longitude: Number(doc.end_longitude) || 0,
      at: str(doc.end_time),
    },
    stops,
    gpsPoints: gps.map((g) => ({
      latitude: Number(g.latitude) || 0,
      longitude: Number(g.longitude) || 0,
      at: str(g.timestamp),
    })),
  };
}

/** Shop visits recorded against one trip. */
async function listVisitsForTrip(tripId: string): Promise<SalesVisit[]> {
  const rows = await listDocs<Record<string, unknown>>(DOCTYPE.salesVisit, {
    fields: ['name', ...Object.values(SALES_VISIT_FIELD)],
    filters: [[SALES_VISIT_FIELD.trip, '=', tripId]],
    orderBy: `${SALES_VISIT_FIELD.checkIn} asc`,
    limit: 0,
  }).catch(ifMissing<Record<string, unknown>[]>([], DOCTYPE.salesVisit));
  return rows.map(toSalesVisit);
}

/** A coordinate pair, or undefined when it is missing or the 0,0 a blank field reads as. */
function fixOf(lat: unknown, lng: unknown): { latitude: number; longitude: number } | undefined {
  if (lat == null || lng == null || lat === '' || lng === '') return undefined;
  const p = { latitude: Number(lat), longitude: Number(lng) };
  return hasFix(p) ? p : undefined;
}

function toSalesVisit(r: Record<string, unknown>): SalesVisit {
  return {
    id: String(r.name),
    person: str(r[SALES_VISIT_FIELD.person]) ?? '',
    date: (str(r[SALES_VISIT_FIELD.date]) ?? '').slice(0, 10),
    tripId: str(r[SALES_VISIT_FIELD.trip]),
    leadId: str(r[SALES_VISIT_FIELD.lead]),
    customerId: str(r[SALES_VISIT_FIELD.customer]),
    checkIn: str(r[SALES_VISIT_FIELD.checkIn]),
    checkOut: str(r[SALES_VISIT_FIELD.checkOut]),
    checkInAt: fixOf(r[SALES_VISIT_FIELD.checkInLatitude], r[SALES_VISIT_FIELD.checkInLongitude]),
    durationMinutes: Number(r[SALES_VISIT_FIELD.durationMinutes]) || 0,
    purpose: str(r[SALES_VISIT_FIELD.purpose]),
    status: str(r[SALES_VISIT_FIELD.status]),
  };
}

async function listSalesVisits(fromIso: string, toIso: string): Promise<SalesVisit[]> {
  const rows = await listDocs<Record<string, unknown>>(DOCTYPE.salesVisit, {
    fields: ['name', ...Object.values(SALES_VISIT_FIELD)],
    filters: [
      [SALES_VISIT_FIELD.date, '>=', fromIso],
      [SALES_VISIT_FIELD.date, '<=', toIso],
    ],
    orderBy: `${SALES_VISIT_FIELD.date} desc`,
    limit: 0,
  }).catch(ifMissing<Record<string, unknown>[]>([], DOCTYPE.salesVisit));

  return rows.map(toSalesVisit);
}

export interface VerifyLegInput {
  tripId: string;
  legId: string;
  /**
   * `verified` — the photo agrees with what the rep typed. The typed figures
   *   are copied into the actual-reading fields so the expense sheet can show
   *   that somebody looked, rather than leaving a blank that reads the same as
   *   never having been checked.
   * `corrected` — the photo disagrees; `actualStart`/`actualEnd` are HR's.
   * `clear` — undo, back to unchecked.
   */
  outcome: 'verified' | 'corrected' | 'clear';
  actualStart?: number;
  actualEnd?: number;
  remarks?: string;
}

/**
 * Record HR's odometer check.
 *
 * `Trip Vehicle Leg` is a child table, so it cannot be written directly —
 * Frappe only accepts child rows through their parent. The whole `legs` array
 * is therefore re-sent with the one leg amended, which is also why the read
 * happens immediately before the write rather than from cached state: another
 * leg may have been checked in between, and re-sending stale rows would
 * quietly revert someone else's work.
 */
async function verifyLeg(input: VerifyLegInput): Promise<Trip> {
  const doc = await getDoc<Record<string, unknown>>(DOCTYPE.trip, input.tripId);
  const legs = Array.isArray(doc.legs) ? (doc.legs as Record<string, unknown>[]) : [];

  const next = legs.map((l) => {
    if (String(l.name) !== input.legId) return l;

    // "Verified" means the photo matched, so the confirmed readings ARE the
    // typed ones — written through rather than left blank.
    const typedStart = Number(l[TRIP_LEG_FIELD.startOdometer]) || 0;
    const typedEnd = Number(l[TRIP_LEG_FIELD.endOdometer]) || 0;

    let notVerified = 0;
    let actualStart = 0;
    let actualEnd = 0;
    if (input.outcome === 'verified') {
      actualStart = typedStart;
      actualEnd = typedEnd;
    } else if (input.outcome === 'corrected') {
      notVerified = 1;
      actualStart = input.actualStart ?? 0;
      actualEnd = input.actualEnd ?? 0;
    }

    return {
      ...l,
      [TRIP_LEG_FIELD.notVerified]: notVerified,
      [TRIP_LEG_FIELD.actualStartOdometer]: actualStart,
      [TRIP_LEG_FIELD.actualEndOdometer]: actualEnd,
      [TRIP_LEG_FIELD.remarks]: input.remarks ?? l[TRIP_LEG_FIELD.remarks] ?? '',
    };
  });

  return saveLegsWithTotals(input.tripId, next);
}

/**
 * Write a trip's `legs` together with the figures derived from them.
 *
 * The trip's own figures are rewritten with the legs, never left behind.
 * Correcting an odometer or changing a vehicle changes what a leg earned, and
 * `estimated_cost`, `total_distance_km` and `primary_mode` are summaries of the
 * legs that nothing else recomputes. Writing only `legs` is what left
 * TRP-00311 claiming ₹371 against ₹185.50 after its leg was changed from Own
 * Vehicle to Bike.
 *
 * The rule is shared with the phone, which does the same on its own saves —
 * see shared/fixtures/trip_totals.json.
 */
async function saveLegsWithTotals(
  tripId: string,
  next: Record<string, unknown>[],
  knownRates?: TripRates,
): Promise<Trip> {
  const rates = knownRates ?? (await getTripRates().catch(() => RATE_FALLBACK));
  const totals = tripTotalsFromLegs(next.map(toLeg), rates);

  const saved = await updateDoc<Record<string, unknown>>(DOCTYPE.trip, tripId, {
    legs: next,
    [TRIP_FIELD.distanceKm]: totals.totalKm,
    [TRIP_FIELD.odometerDistanceKm]: totals.odometerKm,
    [TRIP_FIELD.estimatedCost]: totals.cost,
    [TRIP_FIELD.costBasis]: totals.costBasis,
    // Left alone with no legs: there is nothing to derive it from, and the
    // stored value is at least what the rep originally chose.
    ...(totals.primaryMode ? { [TRIP_FIELD.primaryMode]: totals.primaryMode } : {}),
  });
  return toTrip(saved);
}

export interface ChangeLegVehicleInput extends VehicleChange {
  tripId: string;
  legId: string;
}

/**
 * HR changing the vehicle a leg was recorded on — its mode and number.
 *
 * The usual case is a rep on their own motorbike who picked "Own Vehicle",
 * which pays the car rate: twice what they earned. The leg row is amended the
 * way `withVehicle` in domain/trips.ts describes, then saved with the trip's
 * totals recomputed, through the same read-then-re-send as `verifyLeg`.
 *
 * Unlike `verifyLeg`, the rates must actually be read. The fallback rates are
 * all zero, and a vehicle change written with them would store the trip as
 * earning nothing — better to refuse and say so than to save that.
 *
 * Frappe records the change to the child row in the Trip's version history,
 * with who made it, so there is an audit trail without a remark being added.
 */
async function changeLegVehicle(input: ChangeLegVehicleInput): Promise<Trip> {
  if (!LEG_MODES.some((m) => m.value === input.mode)) {
    throw new Error(`"${input.mode}" is not a mode a leg can be recorded as.`);
  }
  const rates = await getTripRates().catch(() => {
    throw new Error(
      'Could not read the per-km rates from ERPNext, so the new claim cannot be worked out. Nothing was changed.',
    );
  });

  const doc = await getDoc<Record<string, unknown>>(DOCTYPE.trip, input.tripId);
  const legs = Array.isArray(doc.legs) ? (doc.legs as Record<string, unknown>[]) : [];
  if (!legs.some((l) => String(l.name) === input.legId)) {
    throw new Error('That leg is no longer on this trip. Refresh and try again.');
  }

  const next = legs.map((l) => {
    if (String(l.name) !== input.legId) return l;
    const changed = withVehicle(toLeg(l), input);
    return {
      ...l,
      [TRIP_LEG_FIELD.mode]: changed.mode,
      [TRIP_LEG_FIELD.vehicleNo]: changed.vehicleNo ?? '',
      [TRIP_LEG_FIELD.hasOdometer]: changed.hasOdometer ? 1 : 0,
      [TRIP_LEG_FIELD.distanceKm]: changed.distanceKm,
    };
  });

  return saveLegsWithTotals(input.tripId, next, rates);
}

export interface UploadLegPhotoInput {
  tripId: string;
  legId: string;
  /** Which of the leg's two odometer photos this replaces. */
  slot: 'start' | 'end';
  file: File;
}

/** Bigger than this is a photo nobody needed, and Frappe's own limit is near. */
const MAX_PHOTO_BYTES = 10 * 1024 * 1024;

/**
 * Attach an odometer photo to a leg.
 *
 * Two steps, because `Trip Vehicle Leg` is a child table. `upload_file` stores
 * the image against the parent `Trip` and hands back a `file_url`; that url is
 * then written into the child row exactly the way `verifyLeg` writes a
 * reading — re-sending the whole `legs` array, read immediately before the
 * write so a check somebody else saved in between is not reverted.
 *
 * `fieldname` is deliberately NOT sent to `upload_file`. That parameter makes
 * Frappe write the url onto the named field of `docname` itself, and
 * `start_odometer_photo` lives on the child row, not on `Trip` — so passing it
 * either errors or silently lands the url on the wrong document.
 *
 * Private on purpose: an odometer photo is evidence in a pay claim, and
 * `/private/files` is session-gated where `/files` is readable by anyone who
 * has the link. Frappe stamps the resulting `File` record with who uploaded it
 * and when, which is the only record of a photo that HR supplied rather than
 * the rep.
 */
async function uploadLegPhoto(input: UploadLegPhotoInput): Promise<Trip> {
  if (!input.file.type.startsWith('image/')) {
    throw new Error('That is not an image. Odometer photos must be a picture file.');
  }
  if (input.file.size > MAX_PHOTO_BYTES) {
    throw new Error('That image is over 10 MB. Please use a smaller photo.');
  }

  const form = new FormData();
  form.append('file', input.file, input.file.name);
  form.append('doctype', DOCTYPE.trip);
  form.append('docname', input.tripId);
  form.append('is_private', '1');

  // No explicit Content-Type: the browser must set the multipart boundary.
  const { data } = await http.post<{ message?: { file_url?: string } }>(
    METHOD.uploadFile,
    form,
  );
  const fileUrl = data.message?.file_url;
  if (!fileUrl) {
    throw new Error('ERPNext stored the file but returned no URL for it.');
  }

  return setLegPhoto(input.tripId, input.legId, input.slot, fileUrl);
}

/**
 * Take a photo off a leg.
 *
 * Clears the leg's reference and nothing more — the `File` record stays,
 * still attached to the Trip. An odometer photo is evidence in a pay claim:
 * removing it from the leg is a correction (wrong picture, wrong leg), but
 * destroying the file would also destroy the only proof of what had been
 * there, and of who put it there. It remains in the Trip's attachments in
 * Desk for anyone auditing the claim.
 */
async function removeLegPhoto(input: Omit<UploadLegPhotoInput, 'file'>): Promise<Trip> {
  return setLegPhoto(input.tripId, input.legId, input.slot, '');
}

/**
 * An odometer photo the rep sent that reached the Trip but not a leg.
 *
 * The phone uploads a photo first and writes its url onto the leg after. When
 * the upload outlives the phone's patience — one bar of signal, a 20-second
 * timeout — Frappe still stores the file, attached to the Trip, and the leg is
 * saved without it. HR then saw "No photo" beside a picture that was sitting
 * in the Trip's attachments all along (Sep 2026: TRP-00290, 00307, 00615,
 * 00630 and others). Ending the wrong leg and deleting it strands a photo the
 * same way.
 */
export interface StrayOdometerPhoto {
  tripId: string;
  url: string;
  slot: 'start' | 'end';
  /** When ERPNext stored it — for telling two candidates apart. */
  uploadedAt: string;
}

/**
 * Every odometer photo uploaded since `sinceIso` that no leg of its trip uses.
 *
 * Recognised by the phone's own file names, `start_odo…` and `end_odo…`,
 * which is also what says which slot it was taken for. A photo HR deleted off a
 * leg comes back here too, because deleting keeps the file — it is offered,
 * never attached, so that costs one ignored suggestion and nothing more.
 */
async function listStrayOdometerPhotos(trips: Trip[], sinceIso: string): Promise<StrayOdometerPhoto[]> {
  const rows = await listDocs<Record<string, unknown>>(DOCTYPE.file, {
    fields: ['file_url', 'file_name', 'attached_to_name', 'creation'],
    filters: [
      ['attached_to_doctype', '=', DOCTYPE.trip],
      // The trip page asks about one trip; without this it would pull every
      // photo uploaded to any trip since that one's date.
      ...(trips.length === 1 ? [['attached_to_name', '=', trips[0].id] as Filter] : []),
      ['creation', '>=', sinceIso],
      ['file_name', 'like', '%odo%'],
    ],
    orderBy: 'creation desc',
    limit: 0,
  });

  const linked = new Map<string, Set<string>>();
  for (const t of trips) {
    const urls = new Set<string>();
    for (const l of t.legs) {
      if (l.startOdometerPhoto) urls.add(l.startOdometerPhoto);
      if (l.endOdometerPhoto) urls.add(l.endOdometerPhoto);
    }
    linked.set(t.id, urls);
  }

  const out: StrayOdometerPhoto[] = [];
  const seen = new Set<string>();
  for (const r of rows) {
    const tripId = str(r.attached_to_name);
    const url = str(r.file_url);
    const name = str(r.file_name) ?? '';
    const slot = name.startsWith('start_odo') ? 'start' : name.startsWith('end_odo') ? 'end' : null;
    const onTrip = tripId ? linked.get(tripId) : undefined;
    // A trip outside the list is one this caller is not showing.
    if (!tripId || !url || !slot || !onTrip || onTrip.has(url)) continue;
    // Frappe gives an identical upload the same url under a second File row,
    // so one picture can come back twice.
    if (seen.has(url)) continue;
    seen.add(url);
    out.push({ tripId, url, slot, uploadedAt: str(r.creation) ?? '' });
  }
  return out;
}

/** Put a photo that is already on the Trip onto one of its legs. */
async function attachStrayLegPhoto(
  input: Omit<UploadLegPhotoInput, 'file'> & { fileUrl: string },
): Promise<Trip> {
  return setLegPhoto(input.tripId, input.legId, input.slot, input.fileUrl);
}

/**
 * Point one of a leg's photo fields at `fileUrl` ('' to clear it).
 *
 * The same whole-array re-send as `verifyLeg`, read immediately before the
 * write so a check somebody else saved in between is not reverted.
 *
 * Unlike `verifyLeg`, this does NOT rewrite the trip's totals. A photo changes
 * no distance, mode or reading, so the totals it would compute are the ones a
 * reading-writer would. But some trips hold stored totals already known to be
 * wrong, left that way on purpose until someone decides how to correct live
 * money records — recomputing here would make that decision silently, as a
 * side effect of attaching a picture.
 */
async function setLegPhoto(
  tripId: string,
  legId: string,
  slot: UploadLegPhotoInput['slot'],
  fileUrl: string,
): Promise<Trip> {
  const field =
    slot === 'start' ? TRIP_LEG_FIELD.startOdometerPhoto : TRIP_LEG_FIELD.endOdometerPhoto;

  const doc = await getDoc<Record<string, unknown>>(DOCTYPE.trip, tripId);
  const legs = Array.isArray(doc.legs) ? (doc.legs as Record<string, unknown>[]) : [];
  if (!legs.some((l) => String(l.name) === legId)) {
    // Re-sending the array unchanged would "succeed" and change nothing,
    // which reads to the user as a save that worked.
    throw new Error('That leg is no longer on this trip. Refresh and try again.');
  }
  const next = legs.map((l) => (String(l.name) === legId ? { ...l, [field]: fileUrl } : l));

  const saved = await updateDoc<Record<string, unknown>>(DOCTYPE.trip, tripId, {
    legs: next,
  });
  return toTrip(saved);
}

async function listEmployees(): Promise<Employee[]> {
  if (USE_MOCK) return delay(getDb().employees, 80);

  const rows = await listDocs<Record<string, unknown>>(DOCTYPE.employee, {
    fields: [
      'name',
      ...Object.values(EMPLOYEE_FIELD),
    ],
    orderBy: `${EMPLOYEE_FIELD.employeeName} asc`,
    limit: 0,
  }).catch(ifMissing<Record<string, unknown>[]>([], DOCTYPE.employee));

  return rows.map(toEmployee);
}

/** Attendance rows in an inclusive ISO date range. */
async function listAttendance(fromIso: string, toIso: string): Promise<AttendanceRecord[]> {
  if (USE_MOCK) {
    const rows = getDb().attendance.filter((r) => r.date >= fromIso && r.date <= toIso);
    return delay(rows, 80);
  }

  const rows = await listDocs<Record<string, unknown>>(DOCTYPE.attendance, {
    fields: ['name', ...Object.values(ATTENDANCE_FIELD)],
    filters: [
      [ATTENDANCE_FIELD.date, '>=', fromIso],
      [ATTENDANCE_FIELD.date, '<=', toIso],
    ],
    limit: 0,
  }).catch(ifMissing<Record<string, unknown>[]>([], DOCTYPE.attendance));

  return rows.map(toAttendance);
}

/**
 * Mark one employee for one day.
 *
 * Attendance is one document per employee per day, so marking twice must
 * *correct* the existing row rather than add a second one — otherwise a
 * mistyped absence stays on the record forever next to its correction.
 */
async function markAttendance(input: {
  employeeId: string;
  date: string;
  status: AttendanceStatus;
  checkIn?: string;
  checkOut?: string;
  note?: string;
  markedBy: User;
}): Promise<AttendanceRecord> {
  const row: AttendanceRecord = {
    id: `ATT-${input.date}-${input.employeeId}`,
    employeeId: input.employeeId,
    date: input.date,
    status: input.status,
    checkIn: input.checkIn,
    checkOut: input.checkOut,
    note: input.note,
    markedBy: input.markedBy.name,
  };

  if (USE_MOCK) {
    return mutate((d) => {
      const at = d.attendance.findIndex(
        (r) => r.employeeId === input.employeeId && r.date === input.date,
      );
      if (at >= 0) d.attendance[at] = row;
      else d.attendance.push(row);
      return clone(row);
    });
  }

  const existing = await listDocs<{ name: string }>(DOCTYPE.attendance, {
    fields: ['name'],
    filters: [
      [ATTENDANCE_FIELD.employee, '=', input.employeeId],
      [ATTENDANCE_FIELD.date, '=', input.date],
    ],
    limit: 1,
  }).catch(ifMissing<{ name: string }[]>([], DOCTYPE.attendance));

  const body = {
    [ATTENDANCE_FIELD.employee]: input.employeeId,
    [ATTENDANCE_FIELD.date]: input.date,
    [ATTENDANCE_FIELD.status]: ATTENDANCE_STATUS_OUT[input.status],
    [ATTENDANCE_FIELD.checkIn]: input.checkIn ?? null,
    [ATTENDANCE_FIELD.checkOut]: input.checkOut ?? null,
    [ATTENDANCE_FIELD.note]: input.note ?? null,
  };

  const saved = existing[0]
    ? await updateDoc<Record<string, unknown>>(DOCTYPE.attendance, existing[0].name, body)
    : await createDoc<Record<string, unknown>>(DOCTYPE.attendance, body);

  return toAttendance(saved);
}

async function listLeaveRequests(): Promise<LeaveRequest[]> {
  if (USE_MOCK) return delay(getDb().leaveRequests, 80);

  const rows = await listDocs<Record<string, unknown>>(DOCTYPE.leaveApplication, {
    fields: ['name', 'creation', 'department', ...Object.values(LEAVE_FIELD)],
    orderBy: 'creation desc',
    limit: 0,
  }).catch(ifMissing<Record<string, unknown>[]>([], DOCTYPE.leaveApplication));

  return rows.map(toLeaveRequest);
}

/**
 * Approve or reject a request.
 *
 * Approving spends the balance and writes the leave straight onto the
 * attendance sheet for every working day it covers, because an approved leave
 * that still shows as "not marked" on the roster is the thing that gets an
 * employee wrongly recorded absent.
 */
async function decideLeave(input: {
  request: LeaveRequest;
  approve: boolean;
  decidedBy: User;
  note?: string;
}): Promise<LeaveRequest> {
  const { request, approve, decidedBy, note } = input;

  const decided: LeaveRequest = {
    ...request,
    status: approve ? 'approved' : 'rejected',
    decidedAt: nowIso(),
    decidedBy: decidedBy.name,
    decisionNote: note?.trim() || undefined,
  };

  if (USE_MOCK) {
    mutate((d) => {
      const at = d.leaveRequests.findIndex((r) => r.id === request.id);
      if (at >= 0) d.leaveRequests[at] = decided;
      if (!approve) return;

      const employee = d.employees.find((e) => e.id === request.employeeId);
      if (employee && request.type !== 'unpaid') {
        employee.leaveBalance = round3(Math.max(0, employee.leaveBalance - request.days));
      }

      for (
        let date = request.fromDate;
        date <= request.toDate;
        date = shiftDays(date, 1)
      ) {
        if (isWeeklyOff(date)) continue;
        const row: AttendanceRecord = {
          id: `ATT-${date}-${request.employeeId}`,
          employeeId: request.employeeId,
          date,
          status: 'on_leave',
          markedBy: decidedBy.name,
          note: `${LEAVE_TYPE_LABEL[request.type]} — ${request.id}`,
        };
        const existing = d.attendance.findIndex(
          (r) => r.employeeId === request.employeeId && r.date === date,
        );
        if (existing >= 0) d.attendance[existing] = row;
        else d.attendance.push(row);
      }
    });
  } else {
    await updateDoc(DOCTYPE.leaveApplication, request.id, {
      [LEAVE_FIELD.status]: approve ? 'Approved' : 'Rejected',
      [LEAVE_FIELD.decisionNote]: decided.decisionNote ?? null,
    });
  }

  emit({
    kind: 'leave_decided',
    severity: approve ? 'info' : 'warning',
    title: `Leave ${approve ? 'approved' : 'rejected'} — ${request.employeeName}`,
    body: `${LEAVE_TYPE_LABEL[request.type]}, ${formatDate(request.fromDate)} to ${formatDate(request.toDate)} (${request.days} day${request.days === 1 ? '' : 's'}).`,
    audience: ['hr'],
  });

  return decided;
}

// --- ERPNext ⇄ app translation -------------------------------------------

const ATTENDANCE_STATUS_IN: Record<string, AttendanceStatus> = {
  Present: 'present',
  Absent: 'absent',
  'On Leave': 'on_leave',
  'Half Day': 'half_day',
  Holiday: 'holiday',
};

const ATTENDANCE_STATUS_OUT: Record<AttendanceStatus, string> = {
  present: 'Present',
  absent: 'Absent',
  on_leave: 'On Leave',
  half_day: 'Half Day',
  holiday: 'Holiday',
};

const LEAVE_STATUS_IN: Record<string, LeaveStatus> = {
  Open: 'pending',
  Approved: 'approved',
  Rejected: 'rejected',
  Cancelled: 'cancelled',
};

function toEmployee(row: Record<string, unknown>): Employee {
  const relieved = str(row[EMPLOYEE_FIELD.relievedOn]);
  return {
    id: String(row.name),
    name: str(row[EMPLOYEE_FIELD.employeeName]) ?? String(row.name),
    designation: str(row[EMPLOYEE_FIELD.designation]) ?? '—',
    department: toDepartment(str(row[EMPLOYEE_FIELD.department])),
    // Absent on this site; `toEmploymentType` supplies its own default.
    employmentType: toEmploymentType(str(row[OPTIONAL_EMPLOYEE_FIELD.employmentType])),
    joinedOn: (str(row[EMPLOYEE_FIELD.joinedOn]) ?? nowIso()).slice(0, 10),
    // ERPNext keeps a relieving date on some active records; `status` is what
    // actually decides whether someone is still on the books.
    leftOn: str(row[EMPLOYEE_FIELD.status]) === 'Active' ? undefined : relieved?.slice(0, 10),
    phone: str(row[EMPLOYEE_FIELD.phone]),
    email: str(row[EMPLOYEE_FIELD.email]),
    location: str(row[EMPLOYEE_FIELD.branch]),
    reportsTo: str(row[EMPLOYEE_FIELD.reportsTo]),
    userId: str(row[EMPLOYEE_FIELD.user]),
    leaveBalance: Number(row[OPTIONAL_EMPLOYEE_FIELD.leaveBalance] ?? 0) || 0,
  };
}

function toAttendance(row: Record<string, unknown>): AttendanceRecord {
  return {
    id: String(row.name),
    employeeId: String(row[ATTENDANCE_FIELD.employee] ?? ''),
    date: (str(row[ATTENDANCE_FIELD.date]) ?? '').slice(0, 10),
    status: ATTENDANCE_STATUS_IN[str(row[ATTENDANCE_FIELD.status]) ?? ''] ?? 'present',
    checkIn: str(row[ATTENDANCE_FIELD.checkIn])?.slice(11, 16),
    checkOut: str(row[ATTENDANCE_FIELD.checkOut])?.slice(11, 16),
    note: str(row[ATTENDANCE_FIELD.note]),
  };
}

function toLeaveRequest(row: Record<string, unknown>): LeaveRequest {
  const from = (str(row[LEAVE_FIELD.fromDate]) ?? '').slice(0, 10);
  const to = (str(row[LEAVE_FIELD.toDate]) ?? from).slice(0, 10);
  return {
    id: String(row.name),
    employeeId: String(row[LEAVE_FIELD.employee] ?? ''),
    employeeName: str(row[LEAVE_FIELD.employeeName]) ?? '—',
    department: toDepartment(str(row.department)),
    type: toLeaveType(str(row[LEAVE_FIELD.type])),
    fromDate: from,
    toDate: to,
    days: Number(row[LEAVE_FIELD.days] ?? 0) || workingDaysBetween(from, to),
    reason: str(row[LEAVE_FIELD.reason]) ?? '',
    status: LEAVE_STATUS_IN[str(row[LEAVE_FIELD.status]) ?? ''] ?? 'pending',
    appliedAt: str(row.creation) ?? nowIso(),
    decisionNote: str(row[LEAVE_FIELD.decisionNote]),
  };
}

/** ERPNext departments are free text (`Production - MT`); ours are a closed set. */
function toDepartment(raw: string | undefined): Department {
  const head = (raw ?? '').split(' - ')[0]?.trim().toLowerCase();
  return DEPARTMENTS.find((d) => d.toLowerCase() === head) ?? 'Administration';
}

function toEmploymentType(raw: string | undefined): EmploymentType {
  const v = (raw ?? '').toLowerCase();
  if (v.includes('contract')) return 'contract';
  if (v.includes('apprentice') || v.includes('intern') || v.includes('trainee')) return 'apprentice';
  return 'permanent';
}

function toLeaveType(raw: string | undefined): LeaveType {
  const v = (raw ?? '').toLowerCase();
  if (v.includes('sick')) return 'sick';
  if (v.includes('earned') || v.includes('privilege')) return 'earned';
  if (v.includes('without pay') || v.includes('unpaid') || v.includes('loss of pay')) return 'unpaid';
  return 'casual';
}

// ===========================================================================
// THE API SURFACE
// ===========================================================================

/**
 * Everything the app can ask the backend for, grouped by area.
 *
 * Mirrors the `Api` class in the Flutter field-sales app, so the same mental
 * model works across both codebases.
 */
/*
 * --- credit conditions -----------------------------------------------------
 *
 * The terms the GM attaches when letting an over-limit order through. The
 * phone has had these since 22 August 2026; the dashboard gained them on
 * 7 September 2026, because the sales manager raises the escalation here and
 * the GM answers it here.
 *
 * The rule about who may move one lives in `domain/creditCondition.ts` and is
 * pinned by `shared/fixtures/credit_condition.json`, which the phone's suite
 * reads too. It is applied in these functions and not only in the screen:
 * there is no Server Script on this site, so a disabled button stops nobody
 * who can open a console.
 */

export interface CreditCondition {
  id: string;
  customer: string;
  salesPerson: string;
  salesOrder: string;
  condition: string;
  dueDate: string;
  status: string;
  setBy: string;
  setOn: string;
  response: string;
  respondedOn: string;
  closeNote: string;
  closedBy: string;
  closedOn: string;
}

const CONDITION_FIELDS = [
  'name',
  'customer',
  'sales_person',
  'sales_order',
  'condition',
  'due_date',
  'status',
  'set_by',
  'set_on',
  'response',
  'responded_on',
  'close_note',
  'closed_by',
  'closed_on',
];

function toCreditCondition(r: Record<string, unknown>): CreditCondition {
  // `str` yields undefined for a blank, and every consumer here wants a
  // string it can render. Frappe also reads an unset Link back as the string
  // 'null', which would print literally — so that is flattened too.
  const s = (v: unknown): string => {
    const out = str(v) ?? '';
    return out === 'null' ? '' : out;
  };
  return {
    id: s(r.name),
    customer: s(r.customer),
    salesPerson: s(r.sales_person),
    salesOrder: s(r.sales_order),
    condition: s(r.condition),
    dueDate: s(r.due_date),
    status: s(r.status) || COND_OPEN,
    setBy: s(r.set_by),
    setOn: s(r.set_on),
    response: s(r.response),
    respondedOn: s(r.responded_on),
    closeNote: s(r.close_note),
    closedBy: s(r.closed_by),
    closedOn: s(r.closed_on),
  };
}

/**
 * Conditions, optionally narrowed to one customer or one order.
 *
 * Open and Awaiting Review sort first and the soonest deadline leads: what is
 * still owed, in the order it falls due. Closed ones are kept — the record of
 * what was demanded and whether it was met is the point of having them.
 */
async function listCreditConditions(opts: {
  customer?: string;
  salesOrder?: string;
  salesPerson?: string;
} = {}): Promise<CreditCondition[]> {
  const filters: Filter[] = [];
  if (opts.customer) filters.push(['customer', '=', opts.customer]);
  if (opts.salesOrder) filters.push(['sales_order', '=', opts.salesOrder]);
  if (opts.salesPerson) filters.push(['sales_person', '=', opts.salesPerson]);

  const rows = await listDocs<Record<string, unknown>>(DOCTYPE.creditCondition, {
    fields: CONDITION_FIELDS,
    filters,
    orderBy: 'status asc, due_date asc',
    limit: 0,
  });
  return rows.map(toCreditCondition);
}

/**
 * Attach a condition to an approval the GM has just given.
 *
 * Written after the approval and never able to fail it. An approval the GM
 * believes they gave, blocked because the condition would not save, is a worse
 * outcome than a condition nobody recorded — so this reports failure to the
 * caller rather than throwing into the middle of the decision.
 */
async function addCreditCondition(input: {
  customer: string;
  salesPerson: string;
  condition: string;
  dueDate: string;
  salesOrder?: string;
  setBy: string;
}): Promise<CreditCondition | null> {
  try {
    const doc = await createDoc<Record<string, unknown>>(DOCTYPE.creditCondition, {
      customer: input.customer,
      sales_person: input.salesPerson,
      condition: input.condition,
      due_date: input.dueDate,
      status: COND_OPEN,
      ...(input.salesOrder ? { sales_order: input.salesOrder } : {}),
      // A display name, matching custom_approved_by and the other
      // who-did-this fields on this site, which are Data and not Links.
      set_by: input.setBy,
      set_on: frappeNow(),
    });
    return toCreditCondition(doc);
  } catch {
    return null;
  }
}

/**
 * The GM's decision on a condition.
 *
 * `role` is checked here and not merely in the screen. The person under an
 * obligation declaring it satisfied is not accountability, and this is the
 * door that enforces it.
 */
async function decideCreditCondition(input: {
  id: string;
  action: ConditionAction;
  role: string;
  note?: string;
  by: string;
}): Promise<CreditCondition> {
  const current = await getDoc<Record<string, unknown>>(
    DOCTYPE.creditCondition,
    input.id,
  );
  const status = (str(current.status) ?? '') || COND_OPEN;
  const actor = input.role === 'general_manager' ? 'gm' : input.role;
  const next = nextConditionStatus(status, input.action, actor);
  if (!next) {
    throw new Error(
      'Only the general manager can close or reopen a credit condition.',
    );
  }

  const closing = next === COND_CLOSED;
  const body: Record<string, unknown> = { status: next };
  if (input.note?.trim()) body.close_note = input.note.trim();
  // Cleared on reopen, so a reopened condition does not still claim to have
  // been closed by somebody on a date in the past.
  body.closed_by = closing ? input.by : '';
  body.closed_on = closing ? frappeNow() : '';

  const doc = await updateDoc<Record<string, unknown>>(
    DOCTYPE.creditCondition,
    input.id,
    body,
  );

  /*
   * Why it was sent back goes on the order's thread, where the rep reads it
   * under the condition on their phone — the condition card only ever showed
   * a note on closing. A closing note stays on the condition, which already
   * shows it (credit_commitment.json → follow_up). Best-effort: the decision
   * itself is saved.
   */
  const order = notNull(str(current.sales_order));
  if (input.action === 'reopen' && order && input.note?.trim()) {
    await createDoc(DOCTYPE.creditComment, {
      sales_order: order,
      customer: str(current.customer),
      author: input.by,
      author_role: commentAuthorRole('general_manager'),
      posted_on: frappeNow(),
      comment: `Sent back: ${input.note.trim()}`,
    }).catch((e: unknown) => console.warn('Sent back, but the note did not reach the thread.', e));
  }
  return toCreditCondition(doc);
}

/*
 * --- the GM's follow-up ------------------------------------------------------
 *
 * Every order the GM approved, what SAP has made of it, its condition, and
 * the conversation — asked for 25 Sep 2026. See `domain/followUp.ts` for how
 * the screen sorts them and `credit_commitment.json` → `follow_up` for the
 * rules both apps share.
 */

export interface FollowUp {
  order: TeamOrder & { sapInvoice?: string; sapInvoiceDate?: string; placedAt?: string };
  conditions: CreditCondition[];
  /** The rep's latest answer on the thread, if they have given one. */
  lastAnswer?: CreditComment;
  commentCount: number;
}

/**
 * Every order the GM approved, plus any order a condition points at.
 *
 * `custom_gm_approved_by` is what marks one: the GM's approval stamps it and a
 * rejection or an edit clears it, so it holds exactly the approvals that still
 * stand, before and after the push. Conditions are read too, so an order whose
 * approval predates the stamp — or was withdrawn with its condition closed —
 * still shows its history rather than vanishing.
 */
async function listFollowUps(): Promise<FollowUp[]> {
  const fields = ['name', ...Object.values(SALES_ORDER_FIELD)];
  const [approved, conditions] = await Promise.all([
    listDocs<Record<string, unknown>>(DOCTYPE.salesOrder, {
      fields,
      filters: [[SALES_ORDER_FIELD.gmApprovedBy, 'is', 'set']],
      orderBy: `${SALES_ORDER_FIELD.gmApprovedOn} desc`,
      limit: 0,
    }),
    listCreditConditions(),
  ]);

  const have = new Set(approved.map((r) => String(r.name)));
  const missing = [
    ...new Set(conditions.map((c) => c.salesOrder).filter((id) => id && !have.has(id))),
  ];
  const extra = missing.length
    ? await listDocsIn<Record<string, unknown>>(DOCTYPE.salesOrder, 'name', missing, { fields })
    : [];
  const rows = [...approved, ...extra];

  const comments = await listCreditComments(rows.map((r) => String(r.name))).catch(
    () => [] as CreditComment[],
  );

  return rows.map((r) => {
    const id = String(r.name);
    const mine = comments.filter((c) => c.salesOrder === id);
    const answers = mine.filter((c) => c.authorRole === commentAuthorRole('rep'));
    return {
      order: {
        ...toTeamOrder(r),
        sapInvoice: notNull(str(r[SALES_ORDER_FIELD.sapInvoice])),
        sapInvoiceDate: notNull(str(r[SALES_ORDER_FIELD.sapInvoiceDate])),
        placedAt: notNull(str(r[SALES_ORDER_FIELD.placedAt])),
      },
      conditions: conditions.filter((c) => c.salesOrder === id),
      lastAnswer: answers[answers.length - 1],
      commentCount: mine.length,
    };
  });
}

/**
 * The GM's note on an order they approved, at any stage — after SAP has it
 * too. It reaches the rep under the condition on their phone.
 */
async function addFollowUpNote(input: {
  salesOrder: string;
  comment: string;
  role: string | undefined;
  author: string;
}): Promise<CreditComment> {
  const text = input.comment.trim();
  if (!text) throw new Error(COMMENT_EMPTY);
  if (!mayAddFollowUpNote(input.role)) {
    throw new Error('Only the general manager adds follow-up notes.');
  }
  const [order] = await listDocs<Record<string, unknown>>(DOCTYPE.salesOrder, {
    fields: ['name', SALES_ORDER_FIELD.customer],
    filters: [['name', '=', input.salesOrder]],
    limit: 1,
  });
  if (!order) throw new Error('That order could not be found.');
  const doc = await createDoc<Record<string, unknown>>(DOCTYPE.creditComment, {
    sales_order: input.salesOrder,
    customer: str(order[SALES_ORDER_FIELD.customer]),
    author: input.author,
    author_role: commentAuthorRole(input.role),
    posted_on: frappeNow(),
    comment: text,
  });
  return toCreditComment(doc);
}

/*
 * --- comments on the rep's commitment ----------------------------------------
 *
 * While an over-limit order waits, the sales manager and the GM may add what
 * they know beside the rep's commitment — "they paid late twice this year",
 * "take the cheque before loading". The GM reads them before deciding, and the
 * rep reads them under the condition the approval makes.
 *
 * One document each, not a text field appended to, so two managers writing at
 * once cannot overwrite each other. Who may write is `orderActions(...).comment`
 * from `domain/creditCommitment.ts`, asked here against the order as stored.
 */

export interface CreditComment {
  id: string;
  salesOrder: string;
  customer: string;
  author: string;
  /** 'Sales Manager' or 'General Manager'. */
  authorRole: string;
  comment: string;
  postedOn: string;
}

const COMMENT_FIELDS = [
  'name',
  'sales_order',
  'customer',
  'author',
  'author_role',
  'posted_on',
  'comment',
];

function toCreditComment(r: Record<string, unknown>): CreditComment {
  const s = (v: unknown): string => notNull(str(v)) ?? '';
  return {
    id: s(r.name),
    salesOrder: s(r.sales_order),
    customer: s(r.customer),
    author: s(r.author),
    authorRole: s(r.author_role),
    comment: s(r.comment),
    postedOn: s(r.posted_on),
  };
}

/**
 * Every comment on these orders, oldest first — a conversation reads forwards.
 *
 * Through `listDocsIn`, because the list of orders is the caller's and may
 * grow. Chunks come back each in order but not with each other, so the sort
 * is done here — on the naming series, which only ever counts up.
 */
async function listCreditComments(salesOrders: string[]): Promise<CreditComment[]> {
  const rows = await listDocsIn<Record<string, unknown>>(
    DOCTYPE.creditComment,
    'sales_order',
    salesOrders.filter(Boolean),
    { fields: COMMENT_FIELDS, orderBy: 'creation asc' },
  );
  return rows.map(toCreditComment).sort((a, b) => a.id.localeCompare(b.id));
}

async function addCreditComment(input: {
  salesOrder: string;
  comment: string;
  role: string | undefined;
  /** A display name, like `set_by` on a condition. */
  author: string;
}): Promise<CreditComment> {
  const text = input.comment.trim();
  if (!text) throw new Error(COMMENT_EMPTY);

  const [order] = await listDocs<Record<string, unknown>>(DOCTYPE.salesOrder, {
    fields: ['name', SALES_ORDER_FIELD.poStatus, SALES_ORDER_FIELD.customer],
    filters: [['name', '=', input.salesOrder]],
    limit: 1,
  });
  if (!order) throw new Error('That order could not be found.');
  // Whether the order is over the limit does not change who may comment.
  if (!orderActions(input.role, str(order[SALES_ORDER_FIELD.poStatus]), false).comment) {
    throw new Error(
      'Comments close once an order is approved — anything more belongs on the condition.',
    );
  }

  const doc = await createDoc<Record<string, unknown>>(DOCTYPE.creditComment, {
    sales_order: input.salesOrder,
    customer: str(order[SALES_ORDER_FIELD.customer]),
    author: input.author,
    author_role: commentAuthorRole(input.role),
    posted_on: frappeNow(),
    comment: text,
  });
  return toCreditComment(doc);
}

/*
 * --- the SAP credit-limit refresh -------------------------------------------
 *
 * Frappe Cloud cannot reach the SAP LAN, so nothing here talks to SAP. The
 * button raises a flag on a Single doc; a watcher on the office server reads
 * the flags every 15 seconds, runs the sync, and writes the outcome back. See
 * the two Server Scripts `manna_sap_request_sync` and `manna_sap_get_status`
 * on the live site. From 24 Sep 2026 nothing runs on a timer.
 *
 * Every request is accepted. Inside the short cooldown after a run, or while
 * one is running, the flag is still raised and the run follows as soon as it
 * may, so a press is delayed, never dropped. The cooldown itself is kept by
 * the office poller, where a browser console cannot talk past it; `message`
 * says how long the wait will be.
 */

export type SapSyncStatus =
  | 'Idle'
  | 'Queued'
  | 'Running'
  | 'Success'
  | 'Failed'
  | 'Rate Limited';

export interface SapSyncState {
  status: SapSyncStatus;
  lastSyncAt: string | null;
  lastResultMessage: string;
  lastRowsChanged: number;
  cooldownUntil: string | null;
  requestedAt: string | null;
  requestedBy: string | null;
}

export interface SapSyncRequestResult {
  /** True for every request since 24 Sep 2026; kept for an older script. */
  ok: boolean;
  /**
   * Why the run will not start straight away: 'running' (it follows the run in
   * flight) or 'cooldown' (it follows the pause). Empty when it starts now.
   */
  reason?: string;
  retryAt?: string;
  message: string;
}

function toSapSyncState(m: Record<string, unknown>): SapSyncState {
  return {
    status: (str(m.status) as SapSyncStatus) ?? 'Idle',
    lastSyncAt: str(m.last_sync_at) ?? null,
    lastResultMessage: str(m.last_result_message) ?? '',
    lastRowsChanged: Number(m.last_rows_changed ?? 0),
    cooldownUntil: str(m.cooldown_until) ?? null,
    requestedAt: str(m.sync_requested_at) ?? null,
    requestedBy: str(m.sync_requested_by) ?? null,
  };
}

/** Polled every 10 seconds while a run is in flight. */
async function getSapSyncStatus(): Promise<SapSyncState> {
  const { data } = await http.post<{ message: Record<string, unknown> }>(
    '/api/method/manna_sap_get_status',
  );
  return toSapSyncState(data.message ?? {});
}

/**
 * Ask for a refresh. Always queued; `message` is the sentence to show, and
 * says when a request that has to wait will run.
 */
async function requestSapSync(): Promise<SapSyncRequestResult> {
  const { data } = await http.post<{ message: Record<string, unknown> }>(
    '/api/method/manna_sap_request_sync',
  );
  const m = data.message ?? {};
  return {
    ok: Boolean(m.ok),
    reason: str(m.reason),
    retryAt: str(m.retry_at),
    message: str(m.message) ?? '',
  };
}

/*
 * --- the SAP stock refresh ---------------------------------------------------
 *
 * The credit refresh's twin, against a different SAP company: stock is
 * HITECH_PRETREADS_LIVE, credit is MANNA_TREADS_LIVE, and the two have their
 * own control doc (`Hitech Stock Fetch Control`) and their own poller
 * (`Invoke-HitechFetchPoller.ps1`) so that one being down never holds up the
 * other. The Server Scripts answer in the credit refresh's keys, so the same
 * mapper reads both.
 */

async function getStockSyncStatus(): Promise<SapSyncState> {
  const { data } = await http.post<{ message: Record<string, unknown> }>(
    '/api/method/manna_stock_get_status',
  );
  return toSapSyncState(data.message ?? {});
}

async function requestStockSync(): Promise<SapSyncRequestResult> {
  const { data } = await http.post<{ message: Record<string, unknown> }>(
    '/api/method/manna_stock_request_sync',
  );
  const m = data.message ?? {};
  return {
    ok: Boolean(m.ok),
    reason: str(m.reason),
    retryAt: str(m.retry_at),
    message: str(m.message) ?? '',
  };
}

/*
 * --- the SAP order sync ------------------------------------------------------
 *
 * The same shape as the credit refresh above and for the same reason: Frappe
 * Cloud has no route to the SAP LAN, so a manager pressing Sync — in the
 * office or anywhere else — can only raise a flag. A watcher inside the office
 * sees it, logs into SAP, pushes approved orders, pulls SAP's edits and the
 * invoices onto the orders, and writes the outcome back here. An approval
 * raises the same flag (`decideOrder`, `approveLeadOrder`).
 *
 * So the button is honest about being a request, not an action: the manager is
 * told when the floor was last read, not that it has just been read.
 */

export interface OrderSyncState {
  /** Idle | Running | Success | Failed — the Select's only values. */
  status: string;
  /** True while a request is waiting for the on-prem watcher to pick it up. */
  queued: boolean;
  lastSyncAt: string | null;
  lastResultMessage: string;
  lastRowsChanged: number;
  cooldownUntil: string | null;
}

function toOrderSyncState(m: Record<string, unknown>): OrderSyncState {
  return {
    status: str(m.status) ?? 'Idle',
    queued: Number(m.sync_requested ?? m.queued ?? 0) === 1,
    lastSyncAt: str(m.last_sync_at) || null,
    lastResultMessage: str(m.last_result_message) ?? '',
    lastRowsChanged: Number(m.last_rows_changed ?? 0),
    cooldownUntil: str(m.cooldown_until) || null,
  };
}

/** Where the order sync has got to. Safe for any signed-in user. */
async function getOrderSyncState(): Promise<OrderSyncState> {
  const { data } = await http.get<{ message: Record<string, unknown> }>(
    '/api/method/manna_sap_order_get_status',
  );
  return toOrderSyncState(data.message ?? {});
}

/**
 * Ask the on-prem watcher to re-read SAP.
 *
 * Always accepted since 24 Sep 2026 — an approval raises this flag, and a
 * refusal would strand the order. `afterCooldown` says the run waits out the
 * short pause after the last one before it starts; the office poller keeps
 * that pause, so a browser console cannot talk past it.
 */
async function requestOrderSync(): Promise<
  OrderSyncState & { accepted: boolean; afterCooldown: boolean }
> {
  const { data } = await http.post<{ message: Record<string, unknown> }>(
    '/api/method/manna_sap_order_request_sync',
  );
  const m = data.message ?? {};
  return {
    ...toOrderSyncState(m),
    accepted: Boolean(m.accepted),
    afterCooldown: Number(m.after_cooldown ?? 0) === 1,
  };
}

/*
 * --- warehouse stock, in kilos, from SAP ------------------------------------
 *
 * The FG catalogue import of 10 September 2026 put 1,656 items on the site and
 * 23,962.589 kg into `Finished Goods - MT`, and nothing in this codebase read
 * a warehouse. This does.
 *
 * SAP holds the stock as weight. Rolls and belts are derived by
 * `domain/stockFromKg.ts`, which refuses to divide when an item has no
 * weights — 288 items hold about 37,260 kg in SAP with none, and they become
 * eligible to receive it on the next stock sync.
 */

export interface WarehouseStock {
  itemCode: string;
  itemName: string;
  itemGroup: string;
  /** The item's own UOM. 1,639 of the new items are Kg; 17 are not. */
  uom: string;
  kg: number;
  /** From the item master; 0 when unset. */
  beltsPerRoll: number;
  /** Rolls and belts, or an explicit refusal to guess. */
  converted: StockFromKg;
}

/**
 * Everything in the finished-goods warehouse, with weights attached.
 *
 * Two reads and a join in memory rather than one request per item. The Item
 * read goes through `listDocsIn`: the warehouse held 130 rows when this was
 * written and 443 by 24 September 2026, and one `name in (...)` over 443 codes
 * is a URL Frappe Cloud refuses outright.
 */
async function listWarehouseStock(
  warehouse: string = FG_WAREHOUSE,
): Promise<WarehouseStock[]> {
  const bins = await listDocs<Record<string, unknown>>(DOCTYPE.bin, {
    fields: [
      BIN_FIELD.itemCode,
      BIN_FIELD.warehouse,
      BIN_FIELD.actualQty,
      BIN_FIELD.valuationRate,
    ],
    filters: [[BIN_FIELD.warehouse, '=', warehouse]],
    limit: 0,
  });
  if (!bins.length) return [];

  const items = await listDocsIn<Record<string, unknown>>(
    DOCTYPE.item,
    'name',
    bins.map((b) => String(b[BIN_FIELD.itemCode])),
    {
      fields: [
        'name',
        'item_name',
        'item_group',
        'stock_uom',
        ITEM_FIELD.weightPerBelt,
        ITEM_FIELD.beltsPerRoll,
        ITEM_FIELD.weightPerRoll,
      ],
    },
  );
  const byCode = new Map(items.map((i) => [String(i.name), i]));

  return bins.map((b) => {
    const code = String(b[BIN_FIELD.itemCode]);
    const item = byCode.get(code);
    const uom = String(item?.stock_uom ?? '');
    const kg = Number(b[BIN_FIELD.actualQty] ?? 0);
    return {
      itemCode: code,
      itemName: String(item?.item_name ?? code),
      itemGroup: String(item?.item_group ?? ''),
      uom,
      kg,
      beltsPerRoll: Number(item?.[ITEM_FIELD.beltsPerRoll] ?? 0) || 0,
      converted: stockFromKg({
        kg,
        weightPerRoll: Number(item?.[ITEM_FIELD.weightPerRoll] ?? 0),
        beltsPerRoll: Number(item?.[ITEM_FIELD.beltsPerRoll] ?? 0),
        storedWeightPerBelt: Number(item?.[ITEM_FIELD.weightPerBelt] ?? 0),
        // Rolls exist only for weight-based stock. A tin of solution has none,
        // and the question should not be asked of it rather than answered 0.
        isWeighed: uom === 'Kg',
      }),
    };
  });
}

export const Api = {
  auth: {
    login,
    logout,
    restoreSession,
    validateSession,
  },

  catalog: {
    listProducts,
    listCustomers,
    getCustomer,
    checkCredit,
  },

  notify: {
    emit,
    list: listNotifications,
    markRead: markNotificationRead,
    markAllRead: markAllNotificationsRead,
    acknowledge: acknowledgeNotification,
    unreadCount,
    pendingAcks,
  },

  orders: {
    list: listOrders,
    get: getOrder,
    listForProduction,
    listAwaitingApproval,
    create: createOrder,
    updateItems: updateOrderItems,
    approve: approveOrder,
    reject: rejectOrder,
    changeDeliveryDate,
    acknowledgeChange,
    dispatch: dispatchOrder,
    bucketForGrouping,
    compileWeeklyGroup,
    listWeeklyGroups,
  },

  importer: {
    parseProducts,
    parseCustomers,
    commitProducts,
    commitCustomers,
    downloadTemplate,
  },

  hr: {
    listEmployees,
    listAttendance,
    markAttendance,
    listLeaveRequests,
    decideLeave,
  },

  /**
   * The real HR surface on this site — see `domain/attendance.ts`. Reads only;
   * approvals will be added here once the two-stage leave fields exist.
   */
  trips: {
    getRates: getTripRates,
    list: listTrips,
    get: getTrip,
    listVisitsForTrip,
    getTrack: getTripTrack,
    listVisits: listSalesVisits,
    verifyLeg,
    changeLegVehicle,
    uploadLegPhoto,
    removeLegPhoto,
    listStrayOdometerPhotos,
    attachStrayLegPhoto,
  },

  sales: {
    listWarehouseStock,
    getSapSyncStatus,
    requestSapSync,
    getStockSyncStatus,
    requestStockSync,
    getOrderSyncState,
    requestOrderSync,
    listCreditConditions,
    addCreditCondition,
    decideCreditCondition,
    listCreditComments,
    addCreditComment,
    listFollowUps,
    addFollowUpNote,
    listCustomers: listSalesCustomers,
    listOrders: listTeamOrders,
    getOrder: getSalesOrder,
    decideOrder: decideSalesOrder,
    undoOrderRejection,
    listMinimumStock,
    listPhoneStock,
    listItemOptions,
    setFulfilmentMode,
    saveOrderLines,
    listLeadOrders,
    getLeadOrder,
    checkLeadGaps,
    approveLeadOrder,
    rejectLeadOrder,
    listCombinedOrders,
    listApprovalInbox,
    decideInboxItem,
    captureLocation,
    listLeads,
    listRoutesFor,
    assignRoute,
    assignOwner,
    decideLocation,
    listLocationQueue,
  },

  production: {
    listQueue: listProductionQueue,
    listPlantBoard,
    listOrdersForDay,
    listBeltFacts,
    getOrder: getOrderForProduction,
    moveDeliveryDate,
    acknowledgeChange: acknowledgeProductionChange,
    listDispatchableLines,
    listDispatchDrafts,
    getDispatch,
    saveDispatchDraft,
    discardDispatch,
    finalizeDispatch,
  },

  attendance: {
    listSalesPeople,
    listAttendanceLogs,
    listLeaveRequests: listLeaveRequestsLive,
    listRegularizations,
    decideLeave: decideLeaveRequest,
    revokeLeave: revokeLeaveDecision,
    decideRegularization,
    revokeRegularization,
    applyRegularization,
    setAttendance: upsertAttendanceLog,
  },
} as const;

export default Api;
