/**
 * Travel claims — what a trip is worth, and whether it can be trusted.
 *
 * Verified against the live site on 7 Aug 2026:
 *
 *   - A `Trip` belongs to one `sales_person` and carries child `legs`,
 *     `expenses` and `tagged_reps`. A shared trip is ONE trip: the owner
 *     claims it, and everyone else is named in `tagged_csv`.
 *   - Money has two independent halves — **distance** (legs x per-km rate)
 *     and **out of pocket** (the expense rows). They are added, never mixed.
 *   - `primary_mode` "Mixed" means mixed *transport*, not shared travel. A
 *     mixed trip prices leg by leg, each leg at its own mode's rate.
 *
 * Pure module: no React, no Redux, no Axios.
 */

import type { Trip, TripExpense, TripLeg, TripRates, TravelMode } from './types';

/** Rates to fall back on only when the site's Single cannot be read. */
export const RATE_FALLBACK: TripRates = {
  ownCar: 0,
  ownBike: 0,
  companyCar: 0,
  companyBike: 0,
  mixed: 0,
};

/**
 * A day's distance beyond which the odometer is almost certainly a typo.
 *
 * Not a rule about how far anyone may travel — a detector for the reading
 * being entered instead of the difference. One live trip records 35,184 km in
 * a single day and claims a quarter of a million rupees on it.
 */
export const IMPLAUSIBLE_DAILY_KM = 500;

/** The per-km rate for a mode. Unknown modes earn nothing rather than guess. */
export function rateFor(mode: TravelMode, rates: TripRates): number {
  switch (mode) {
    case 'Own Vehicle':
      return rates.ownCar;
    case 'Bike':
      return rates.ownBike;
    case 'Company Vehicle (Car)':
      return rates.companyCar;
    case 'Company Vehicle (Bike)':
      return rates.companyBike;
    case 'Mixed':
      return rates.mixed;
    default:
      return 0;
  }
}

// ------------------------------------------------------- mode, from legs ---

/**
 * The modes actually travelled, taken from the legs.
 *
 * `Trip.primary_mode` is a **separate stored field**, not a summary of the
 * legs, and nothing keeps the two in step — there are no server scripts here.
 * Changing a leg from Own Vehicle to Bike in the Desk leaves `primary_mode`
 * saying Own Vehicle, and reading it then reports a mode nobody drove and a
 * rate nobody earned. TRP-00257 on 11 Aug 2026 is exactly that: leg `Bike`,
 * `primary_mode` `Own Vehicle`, ₹553 stored against ₹276.50 actually due.
 */
export function modesOf(trip: Trip): TravelMode[] {
  return [...new Set(trip.legs.map((l) => l.mode).filter(Boolean))];
}

/**
 * What to show in a Mode column.
 *
 * Derived from the legs. Several modes read as "Mixed" plus the list, because
 * a trip that was half bike and half car is not honestly either. With no legs
 * at all there is nothing to derive, so the stored field is the only thing
 * left — and it is at least what the rep originally chose.
 */
export function displayMode(trip: Trip): string {
  const modes = modesOf(trip);
  if (modes.length === 0) return trip.primaryMode || '—';
  if (modes.length === 1) return modes[0];
  return `Mixed — ${modes.join(', ')}`;
}

/**
 * Whether `primary_mode` disagrees with the legs.
 *
 * Surfaced rather than silently corrected: the stale field is what the mobile
 * app and any ERPNext report still read, so a disagreement is a live problem
 * on other screens, not a display detail here.
 */
export function primaryModeStale(trip: Trip): boolean {
  const modes = modesOf(trip);
  if (modes.length === 0) return false;
  if (modes.length > 1) return trip.primaryMode !== 'Mixed';
  return modes[0] !== trip.primaryMode;
}

/**
 * Whether the stored `estimated_cost` disagrees with what the legs now earn.
 *
 * A tolerance of one rupee absorbs rounding; anything above that is a real
 * gap, and on TRP-00257 it is ₹276.50 against ₹553.
 */
export function storedCostStale(trip: Trip, rates: TripRates): boolean {
  if (!trip.legs.length) return false;
  return Math.abs(trip.estimatedCost - travelClaim(trip, rates)) > 1;
}

// ------------------------------------------------------------ odometers ---

export interface Reading {
  start: number;
  end: number;
  /** True when HR's figures differ from the rep's — a real correction. */
  corrected: boolean;
}

/** Has HR recorded what the photo actually says, either way? */
export function hasCheckedReading(leg: TripLeg): boolean {
  return leg.actualStartOdometer > 0 || leg.actualEndOdometer > 0;
}

/**
 * Where a leg stands in the check.
 *
 * Three states, and the difference between the first two is the point:
 * `unchecked` means nobody has compared the photo with the typed figure yet,
 * while `verified` means somebody has and they agree. An expense sheet that
 * cannot tell those apart is asking HR to trust a number no one has looked at.
 */
export type CheckState = 'unchecked' | 'verified' | 'corrected';

export function checkState(leg: TripLeg): CheckState {
  if (leg.notVerified) return hasCheckedReading(leg) ? 'corrected' : 'unchecked';
  return hasCheckedReading(leg) ? 'verified' : 'unchecked';
}

export function isVerified(leg: TripLeg): boolean {
  return checkState(leg) === 'verified';
}

/**
 * The odometer readings a claim should actually be computed from.
 *
 * HR's figures win once they exist. A ticked "differs" with both fields still
 * blank means *flagged, not yet corrected* — pricing that at zero would
 * quietly dock the rep before anyone had checked anything.
 */
export function effectiveReading(leg: TripLeg): Reading {
  if (hasCheckedReading(leg)) {
    return {
      start: leg.actualStartOdometer,
      end: leg.actualEndOdometer,
      corrected:
        leg.actualStartOdometer !== leg.startOdometer ||
        leg.actualEndOdometer !== leg.endOdometer,
    };
  }
  return { start: leg.startOdometer, end: leg.endOdometer, corrected: false };
}

/**
 * Distance for one leg, in km. Never negative.
 *
 * Only a start and an end reading make a measurement. With one of them
 * missing, the stored `leg_distance_km` cannot be trusted: the phone wrote it
 * as end − 0, and TRP-01152 claimed 3,907 km that way for a 6 km day. Such a
 * leg counts as zero until HR enters the missing reading. Pinned by
 * `shared/fixtures/leg_distance.json`.
 */
export function legDistance(leg: TripLeg): number {
  if (!leg.hasOdometer) return Math.max(0, leg.distanceKm);
  const { start, end } = effectiveReading(leg);
  if (start > 0 && end > 0) return Math.max(0, round1(end - start));
  // Neither reading: an older leg recorded as a bare distance.
  if (!(start > 0) && !(end > 0)) return Math.max(0, leg.distanceKm);
  return 0;
}

/**
 * An odometer leg that has ended with no start reading. It pays nothing
 * (see `legDistance`) and needs HR to read the start off the photo.
 */
export function missingStartReading(leg: TripLeg): boolean {
  if (!leg.hasOdometer) return false;
  const { start, end } = effectiveReading(leg);
  return end > 0 && !(start > 0);
}

/** Has HR flagged this leg but not yet supplied the real numbers? */
export function awaitingCorrection(leg: TripLeg): boolean {
  return leg.notVerified && !hasCheckedReading(leg);
}

/** A leg worth a human look: it has a photo to check, or the numbers look wrong. */
export function needsCheck(leg: TripLeg): boolean {
  if (!leg.hasOdometer) return false;
  if (legDistance(leg) > IMPLAUSIBLE_DAILY_KM) return true;
  if (missingStartReading(leg)) return true;
  if (leg.notVerified) return true;
  // Already confirmed against the photo — no longer anybody's work.
  if (isVerified(leg)) return false;
  return Boolean(leg.startOdometerPhoto || leg.endOdometerPhoto);
}

export function isImplausible(leg: TripLeg): boolean {
  return legDistance(leg) > IMPLAUSIBLE_DAILY_KM;
}

/**
 * A trip's distance, recomputed from its legs.
 *
 * NOT `Trip.total_distance_km`. That field holds what the rep's app worked out
 * from the typed odometer, so a leg HR has since corrected leaves the stored
 * total stale — and the total is what a month's kilometres, and therefore the
 * travel claim, are summed from. Recomputing from `legDistance` means one
 * corrected reading flows through the row, the month and the payout together.
 *
 * Falls back to the stored figure only when a trip has no legs at all.
 */
export function tripDistance(trip: Trip): number {
  if (!trip.legs.length) return Math.max(0, trip.distanceKm);
  return round1(trip.legs.reduce((sum, l) => sum + legDistance(l), 0));
}

// ---------------------------------------------------------------- money ---

/**
 * Money for one leg: distance at its own mode's rate, plus a Mixed leg's fare.
 *
 * `claimed_amount` on a **Mixed** leg is a ticket — a bus or train fare that
 * is not per kilometre — and it was being dropped here until 25 August 2026.
 * Five of Prashanth's trips are a Mixed leg with no distance and a fare of
 * ₹168 to ₹1,088; this read every one of them as ₹0 and reported the real
 * stored figure as stale. Had anybody "corrected" the trips to match, he would
 * have lost ₹3,121.
 *
 * Only on Mixed. A claimed amount on a Bike leg is not added — the kilometres
 * already paid for that journey, and adding it would pay for it twice.
 */
export function legClaim(leg: TripLeg, rates: TripRates): number {
  const perKm = legDistance(leg) * rateFor(leg.mode, rates);
  const fare = leg.mode === 'Mixed' ? leg.claimedAmount || 0 : 0;
  return round2(perKm + fare);
}

/** What a trip's stored fields must say, given its legs. */
export interface TripTotals {
  totalKm: number;
  odometerKm: number;
  cost: number;
  /** Null with no legs — nothing to derive it from, so leave the stored one. */
  primaryMode: string | null;
  costBasis: 'Odometer' | 'GPS Distance';
}

/**
 * Recompute a trip's stored figures from its legs.
 *
 * The legs are the record of what was driven; `estimated_cost`,
 * `primary_mode`, `total_distance_km` and `cost_basis` are summaries of them
 * and must be rewritten whenever a leg changes. Nothing on this site does that
 * for us — there are no server scripts — so every writer calls this.
 *
 * TRP-00311 is what happens otherwise: a leg edited from Own Vehicle to Bike
 * left `estimated_cost` at the ₹7 rate, claiming ₹371 against ₹185.50 earned.
 *
 * Pinned by `shared/fixtures/trip_totals.json`, which the phone reads too.
 */
export function tripTotalsFromLegs(legs: TripLeg[], rates: TripRates): TripTotals {
  let totalKm = 0;
  let odometerKm = 0;
  let cost = 0;
  const modes = new Set<string>();

  for (const leg of legs) {
    const km = legDistance(leg);
    totalKm += km;
    if (leg.hasOdometer) odometerKm += km;
    cost += legClaim(leg, rates);
    if (leg.mode) modes.add(leg.mode);
  }

  return {
    totalKm: round1(totalKm),
    odometerKm: round1(odometerKm),
    cost: round2(cost),
    primaryMode:
      modes.size === 0 ? null : modes.size === 1 ? [...modes][0] : 'Mixed',
    costBasis: odometerKm > 0 ? 'Odometer' : 'GPS Distance',
  };
}

// ------------------------------------------------------ changing vehicle ---

/**
 * The modes a leg can be recorded as — the phone's "Start vehicle leg" list,
 * in its order and with its labels, so HR and the rep pick from the same
 * words. See `_startLeg` in `app/lib/screens/trips/trip_detail_screen.dart`.
 */
export const LEG_MODES: ReadonlyArray<{ value: TravelMode; label: string }> = [
  { value: 'Own Vehicle', label: 'Own Vehicle (car)' },
  { value: 'Bike', label: 'Bike (own)' },
  { value: 'Company Vehicle (Car)', label: 'Company Vehicle (Car)' },
  { value: 'Company Vehicle (Bike)', label: 'Company Vehicle (Bike)' },
  { value: 'Bus', label: 'Bus / Train' },
  { value: 'Taxi', label: 'Taxi' },
  { value: 'Mixed', label: 'Mixed' },
];

/**
 * Whether a mode is read off an odometer. The phone's `isOdoMode`, which is
 * what sets `has_odometer` when a leg is started — a bus, a taxi or a mixed
 * journey has no dial to photograph.
 */
export function modeHasOdometer(mode: TravelMode): boolean {
  return (
    mode === 'Own Vehicle' ||
    mode === 'Bike' ||
    mode === 'Company Vehicle (Car)' ||
    mode === 'Company Vehicle (Bike)'
  );
}

export interface VehicleChange {
  mode: TravelMode;
  vehicleNo: string;
}

/**
 * A leg as it reads once HR has changed its vehicle.
 *
 * Changing the vehicle changes the RATE, not the journey. A rep recorded as
 * "Own Vehicle" who was on a motorbike drove the same kilometres either way —
 * TRP-00311 is exactly that — so the distance is carried across:
 *
 * - Into a mode with no odometer, `distanceKm` takes the leg's distance as it
 *   stood, including any reading HR corrected. Left alone, it would fall back
 *   to the stored `leg_distance_km`, which a correction never rewrites, and
 *   the corrected kilometres would quietly be undone by a mode change.
 * - Into an odometer mode, the readings still govern, exactly as for a leg the
 *   rep started that way.
 *
 * Readings, photos, the HR check, the claimed fare and the approval are left
 * as they are. A Mixed fare is ignored on other modes by `legClaim` rather
 * than deleted, so changing a leg to Bike and back does not lose the ticket.
 */
export function withVehicle(leg: TripLeg, change: VehicleChange): TripLeg {
  const hasOdometer = modeHasOdometer(change.mode);
  return {
    ...leg,
    mode: change.mode,
    vehicleNo: change.vehicleNo.trim() || undefined,
    hasOdometer,
    distanceKm: hasOdometer ? leg.distanceKm : legDistance(leg),
  };
}

/** Distance money for a whole trip — every leg at its own mode's rate. */
export function travelClaim(trip: Trip, rates: TripRates): number {
  return round2(trip.legs.reduce((sum, l) => sum + legClaim(l, rates), 0));
}

/** What the rep actually paid out: allowances, lodging, tickets. */
export function outOfPocket(trip: Trip): number {
  return round2(trip.expenses.reduce((sum, e) => sum + (e.amount || 0), 0));
}

/** What HR has approved so far of that out-of-pocket total. */
export function approvedOutOfPocket(trip: Trip): number {
  return round2(trip.expenses.reduce((sum, e) => sum + (e.approvedAmount || 0), 0));
}

/** The full claim for a trip: distance money plus out of pocket. */
export function tripClaim(trip: Trip, rates: TripRates): number {
  return round2(travelClaim(trip, rates) + outOfPocket(trip));
}

export function expenseByCategory(trip: Trip, category: string): number {
  return round2(
    trip.expenses
      .filter((e) => (e.category || '').toLowerCase() === category.toLowerCase())
      .reduce((sum, e) => sum + (e.amount || 0), 0),
  );
}

export function dailyAllowance(trip: Trip): number {
  return expenseByCategory(trip, 'Daily Allowance');
}

/** Everything that is not the daily allowance — lodging, bus and train tickets. */
export function billedExpenses(trip: Trip): number {
  return round2(
    trip.expenses
      .filter((e) => (e.category || '').toLowerCase() !== 'daily allowance')
      .reduce((sum, e) => sum + (e.amount || 0), 0),
  );
}

export function hasBills(trip: Trip): TripExpense[] {
  return trip.expenses.filter((e) => e.hasBill && e.billPhoto);
}

// --------------------------------------------------------------- shared ---

/** `|Renjith|Saneesh|` -> `['Renjith', 'Saneesh']`. */
export function parseTagged(csv?: string): string[] {
  if (!csv) return [];
  return csv
    .split('|')
    .map((s) => s.trim())
    .filter(Boolean);
}

export function isShared(trip: Trip): boolean {
  return trip.taggedReps.length > 0;
}

/** Everyone the cost covered — the owner plus whoever travelled along. */
export function headcount(trip: Trip): number {
  return 1 + trip.taggedReps.length;
}

/**
 * Cost per head, for information only.
 *
 * The claim is never split: it is owed in full to whoever paid. This figure
 * exists so HR can see that a ₹1,764 trip carrying three people was cheaper
 * per person than three solo ones — not so anyone can divide the payment.
 */
export function costPerHead(trip: Trip, rates: TripRates): number {
  return round2(tripClaim(trip, rates) / headcount(trip));
}

/** How this trip should read on one person's sheet. */
export type Participation = 'owner' | 'joined' | 'none';

export function participationOf(trip: Trip, person: string): Participation {
  if (trip.person === person) return 'owner';
  if (trip.taggedReps.includes(person)) return 'joined';
  return 'none';
}

/**
 * Trips to show on one person's monthly sheet.
 *
 * Includes the ones they were tagged on: a day where somebody else paid still
 * has to appear, or the sheet reads as if they did nothing that day.
 */
export function tripsFor(trips: Trip[], person: string): Trip[] {
  return trips
    .filter((t) => participationOf(t, person) !== 'none')
    .sort((a, b) => a.date.localeCompare(b.date));
}

/**
 * Did this person's team manager travel with them on this trip?
 *
 * Two shapes count, because either party can own the document: the rep's own
 * trip with the manager tagged on it, or the manager's trip with the rep
 * tagged. Both mean the same thing on the ground — they were in the vehicle
 * together — and the weekly report counts them the same way.
 */
export function travelledWithManager(
  trip: Trip,
  personId: string,
  /**
   * The manager's **Sales Person name**, not their team token.
   *
   * This is the whole bug this signature exists to prevent. A team is stored
   * as a short token — `Pareeth` — while the manager's own record is named
   * `Pareeth Kb`, and a trip tags the record name. Comparing the token against
   * the tags matches nothing, so "Shop visit with manager" read zero on every
   * row even with the trips sitting there: on 18 Aug 2026 TRP-00258 and
   * TRP-00301 both carried `|Pareeth Kb|` and neither was ever counted.
   *
   * Resolve it with `managerNameFor` rather than passing `person.teamManager`.
   */
  managerName: string,
): boolean {
  if (!managerName) return false;
  const role = participationOf(trip, personId);
  // They have to have been on it. A trip between two colleagues is not a trip
  // with the manager for somebody who stayed behind.
  if (role === 'none') return false;
  // The manager took them out, or they took the manager along. Both count, and
  // the ask named both.
  if (trip.person === managerName) return true;
  return trip.taggedReps.includes(managerName);
}

/** Distinct days on which any of these trips happened. */
export function distinctDays(trips: Trip[]): number {
  return new Set(trips.map((t) => t.date)).size;
}

/**
 * Team-level cost, counting each trip once.
 *
 * A shared trip appears on several sheets; summing per person would bill it
 * two or three times over.
 */
export function teamClaim(trips: Trip[], rates: TripRates): number {
  const seen = new Set<string>();
  let total = 0;
  for (const t of trips) {
    if (seen.has(t.id)) continue;
    seen.add(t.id);
    total += tripClaim(t, rates);
  }
  return round2(total);
}

// ---------------------------------------------------------------- utils ---

function round1(n: number): number {
  return Math.round(n * 10) / 10;
}

function round2(n: number): number {
  return Math.round(n * 100) / 100;
}

// ---------------------------------------------------- shared-trip expenses ---

/**
 * Whose money an expense on a shared trip was.
 *
 * One rep raises the trip and tags the colleagues who travelled with them, so
 * "whose expense is this" stops being obvious the moment there is more than one
 * person in the car. A lunch is one person's; a toll is everybody's.
 *
 * Untagged means **common** — it belongs to the journey, not to whoever
 * happened to key it in. That is the safer default: attributing a shared toll
 * to the person who typed it would quietly load their sheet with the team's
 * costs, and nobody would notice until somebody queried a claim.
 *
 * Paired with `app/lib/core/expenses.dart`; pinned by
 * `shared/fixtures/trip_sharing.json`.
 */
export const EXPENSE_OWNER_FIELD = 'custom_for_person';

/** Frappe returns an unset Link as null, '' or the string 'null'. */
function linkValue(v: unknown): string | null {
  const s = typeof v === 'string' ? v.trim() : v == null ? '' : String(v).trim();
  return s === '' || s === 'null' || s === 'undefined' ? null : s;
}

/**
 * An expense in either representation.
 *
 * The same row is read raw off ERPNext (`custom_for_person`) in one place and
 * as a mapped `TripExpense` (`forPerson`) in another. One function that accepts
 * both is better than two that can drift, or a cast that hides the difference.
 */
export interface ExpenseLike {
  amount?: unknown;
  custom_for_person?: unknown;
  forPerson?: unknown;
}

export function expenseOwner(expense: ExpenseLike): string | null {
  return linkValue(expense[EXPENSE_OWNER_FIELD] ?? expense.forPerson);
}

export function isCommonExpense(expense: ExpenseLike): boolean {
  return expenseOwner(expense) === null;
}

export interface ExpenseSplit {
  /** Person → the expenses tagged to them, summed. */
  own: Map<string, number>;
  /** Untagged: the journey's own costs. */
  common: number;
  /** Everything on the trip, however it is tagged. */
  total: number;
}

/**
 * Split a trip's expenses by who they belong to.
 *
 * The common pot is **reported, not divided**. Nobody asked for it to be split
 * between the travellers, and inventing a division would put money on somebody's
 * sheet that was never agreed with them.
 */
export function splitExpenses(expenses: ExpenseLike[]): ExpenseSplit {
  const own = new Map<string, number>();
  let common = 0;
  let total = 0;

  for (const e of expenses) {
    const amount = Number(e.amount) || 0;
    total += amount;
    const owner = expenseOwner(e);
    if (owner === null) common += amount;
    // Counted even when the owner is not on the trip. The tag is a statement
    // about whose money it was; dropping it would lose the amount entirely.
    else own.set(owner, (own.get(owner) ?? 0) + amount);
  }

  const round2 = (n: number) => Math.round(n * 100) / 100;
  for (const [k, v] of own) own.set(k, round2(v));
  return { own, common: round2(common), total: round2(total) };
}

/** What one person personally spent on a trip. Excludes the common pot. */
export function personalExpense(expenses: ExpenseLike[], person: string): number {
  return splitExpenses(expenses).own.get(person) ?? 0;
}

/**
 * What one person claims off a trip.
 *
 * `tripClaim` is the trip's whole cost and belongs to nobody in particular.
 * Once several people travel together that is not the same as what any one of
 * them is owed, and using it per person double-counts: the owner was being
 * charged every expense on the trip *and* the colleague was shown their own
 * tagged expenses separately, so the same lunch appeared on two sheets.
 *
 * The split:
 *
 *   - **the owner** claims the travel money, the common pot, and anything
 *     tagged to them. Travel is claimed once, in full, by whoever raised the
 *     trip — that rule predates this and is unchanged. The common pot goes with
 *     it: the toll and the fuel were paid by the person driving;
 *   - **anyone else** claims only what is tagged to them. They did not pay for
 *     the vehicle and are not claiming for it.
 *
 * Summed across everybody this is exactly `tripClaim`, which is the property
 * that says nothing has been lost or invented. There is a test for it.
 */
export function claimFor(trip: Trip, person: string, rates: TripRates): number {
  const split = splitExpenses(trip.expenses);
  const mine = split.own.get(person) ?? 0;
  if (trip.person === person) {
    return round2(travelClaim(trip, rates) + split.common + mine);
  }
  return round2(mine);
}

/** Everyone with money on this trip — the owner, plus anyone tagged. */
export function claimants(trip: Trip): string[] {
  const split = splitExpenses(trip.expenses);
  return [...new Set([trip.person, ...split.own.keys()])].filter(Boolean);
}
