/**
 * One trip, in full — where an odometer reading came from.
 *
 * The verification screen shows a leg out of context; this is the context.
 * Who travelled, when they started and finished, every leg with its own mode,
 * rate and odometer photos, what was spent, which shops were visited, and who
 * else was in the vehicle. It is the page HR opens before deciding a reading
 * is wrong.
 *
 * Every odometer photo ERPNext holds for the trip is on this page: each leg's
 * own, and any the rep sent that reached the trip but no leg. Until Oct 2026
 * it showed bills and no odometer photos at all, so a trip looked here as if
 * the rep had sent none while ERPNext's Trip form showed them on every leg.
 *
 * Read-only. Corrections belong on the verification screen, so there is one
 * place to make them.
 */

import { lazy, Suspense, useEffect, useMemo, useState } from 'react';
import { Link, useParams } from 'react-router-dom';
import type { SalesVisit, Trip, TripExpense, TripLeg, TripRates, TripTrack } from '@/domain/types';
import {
  awaitingCorrection,
  billedExpenses,
  costPerHead,
  dailyAllowance,
  effectiveReading,
  headcount,
  isImplausible,
  isShared,
  displayMode,
  legClaim,
  legDistance,
  primaryModeStale,
  storedCostStale,
  outOfPocket,
  rateFor,
  travelClaim,
  tripClaim,
  tripDistance,
} from '@/domain/trips';
import { clockOf, shiftIso } from '@/domain/attendance';
import { formatDate } from '@/domain/orderRules';
import {
  checkDistance,
  hasFix,
  haversineKm,
  mapsUrl,
  pathKm,
  routeOf,
  waypointsOf,
} from '@/domain/geo';
import { Api, type StrayOdometerPhoto } from '@/api/client';
import { Alert, Badge, Button, Card, Empty } from '@/components/ui';
import { money } from '@/components/common/format';
import { Tile } from '@/components/common/Tile';
import { RefreshButton } from '@/components/common/RefreshButton';
import { ChangeVehicleModal } from './ChangeVehicleModal';
import '@/components/layout/layout.css';
import './attendance.css';
import '@/features/approvals/approvals.css';
import './trip-map.css';

/*
 * Leaflet and its CSS are ~165 kB and only this screen needs them, so they
 * load when a trip is opened rather than on every page in the app.
 */
const TripMap = lazy(() => import('./TripMap').then((m) => ({ default: m.TripMap })));

const VERDICT: Record<string, { label: string; tone: 'ok' | 'warn' | 'danger' | 'neutral' }> = {
  consistent: { label: 'Consistent', tone: 'ok' },
  far_above: { label: 'Well above the minimum', tone: 'warn' },
  impossible: { label: 'Below the minimum — impossible', tone: 'danger' },
  no_evidence: { label: 'No location evidence', tone: 'neutral' },
  unknown: { label: 'Cannot be checked', tone: 'neutral' },
};

/** A photo enlarged over the page — a bill, or one side of an odometer. */
interface Viewing {
  src: string;
  title: string;
  /** Shown dim beside the title: the amounts on a bill, the reading on a dial. */
  detail?: string;
}

export function TripDetailPage() {
  const { tripId = '' } = useParams();
  /*
   * The photo being looked at, or null.
   *
   * HR checks a claim against the receipt or the dial, and a link that
   * navigates away made that a round trip per row — open, squint, come back,
   * lose your place in the table. The thumbnail answers most rows without a
   * click.
   */
  const [viewing, setViewing] = useState<Viewing | null>(null);

  useEffect(() => {
    if (!viewing) return;
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') setViewing(null);
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [viewing]);

  const [trip, setTrip] = useState<Trip | null>(null);
  /** Odometer photos the rep sent that reached this trip but none of its legs. */
  const [strays, setStrays] = useState<StrayOdometerPhoto[]>([]);
  /** The leg whose vehicle is being changed, or null. */
  const [changingLeg, setChangingLeg] = useState<TripLeg | null>(null);
  const [visits, setVisits] = useState<SalesVisit[]>([]);
  const [rates, setRates] = useState<TripRates | null>(null);
  const [track, setTrack] = useState<TripTrack | null>(null);
  const [roadKm, setRoadKm] = useState<number | undefined>(undefined);
  /** Bumped to re-run the load effect — the Refresh button's only job. */
  const [tick, setTick] = useState(0);
  /** Somebody else travelled too, so an expense has more than one owner. */
  const shared = trip ? isShared(trip) : false;

  /**
   * This trip's odometer photos that no leg uses, checked against the legs as
   * they stand now rather than as they were when the photos were listed.
   */
  const unlinked = useMemo(() => {
    if (!trip) return [];
    const used = new Set(trip.legs.flatMap((l) => [l.startOdometerPhoto, l.endOdometerPhoto]));
    return strays.filter((p) => !used.has(p.url));
  }, [trip, strays]);

  /**
   * Could one of the unlinked photos fill a leg's empty slot? Then it is work
   * for Odometer check. If every leg already has its own, they are retakes.
   * The same test Odometer check uses to offer "Use this photo".
   */
  const recoverable = useMemo(
    () =>
      !!trip &&
      unlinked.some((p) =>
        trip.legs.some(
          (l) => l.hasOdometer && (p.slot === 'start' ? !l.startOdometerPhoto : !l.endOdometerPhoto),
        ),
      ),
    [trip, unlinked],
  );

  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);

  /** The plotted route and the verdict on the claimed distance. */
  const geo = useMemo(() => {
    if (!track) return { waypoints: [], check: checkDistance({ claimedKm: 0, straightKm: 0, stops: 0 }) };
    const waypoints = waypointsOf({
      start: track.start,
      end: track.end,
      visits: track.stops,
      gpsPoints: track.gpsPoints,
    });
    const stops = routeOf(waypoints);
    return {
      waypoints,
      check: checkDistance({
        claimedKm: track.trip.distanceKm,
        straightKm: pathKm(stops),
        roadKm,
        stops: stops.length,
      }),
    };
  }, [track, roadKm]);

  /**
   * The GPS log, with the gap to the previous fix on each row.
   *
   * The gaps are what make the sparseness legible. A list of five coordinates
   * looks like a track until you see that four hours passed between the first
   * two — at which point it is obviously a handful of samples, and the reader
   * stops expecting the map to show a journey.
   */
  const gps = useMemo(() => {
    const points = track?.gpsPoints ?? [];
    return points.map((g, i) => {
      const prev = i > 0 ? points[i - 1] : undefined;
      const moved = prev && hasFix(prev) && hasFix(g) ? haversineKm(prev, g) : undefined;
      let gapLabel = '—';
      if (prev?.at && g.at) {
        const mins = Math.round(
          (new Date(g.at.replace(' ', 'T')).getTime() -
            new Date(prev.at.replace(' ', 'T')).getTime()) /
            60000,
        );
        if (Number.isFinite(mins)) {
          gapLabel =
            mins >= 60 ? `${Math.floor(mins / 60)}h ${String(mins % 60).padStart(2, '0')}m` : `${mins}m`;
        }
      }
      return {
        ...g,
        gapLabel,
        movedLabel: moved == null ? '—' : `${moved.toFixed(1)} km`,
      };
    });
  }, [track]);

  useEffect(() => {
    let live = true;
    setLoading(true);
    setError(null);
    setRoadKm(undefined);
    Promise.all([
      Api.trips.get(tripId).then(async (t) => ({
        t,
        // Needs the legs to know which photos they already use. A failure
        // costs the unlinked photos, not the page. A day early in case the
        // trip's date and the upload straddle midnight.
        s: await Api.trips
          .listStrayOdometerPhotos([t], shiftIso(t.date, -1))
          .catch(() => [] as StrayOdometerPhoto[]),
      })),
      Api.trips.listVisitsForTrip(tripId),
      Api.trips.getRates(),
      // The route is assembled from several documents, so a failure here must
      // not cost the rest of the page.
      Api.trips.getTrack(tripId).catch(() => null),
    ])
      .then(([{ t, s }, v, r, k]) => {
        if (!live) return;
        setTrip(t);
        setStrays(s);
        setVisits(v);
        setRates(r);
        setTrack(k);
      })
      .catch((e: unknown) => {
        if (live) setError(e instanceof Error ? e.message : 'Could not read this trip.');
      })
      .finally(() => {
        if (live) setLoading(false);
      });
    return () => {
      live = false;
    };
  }, [tripId, tick]);

  return (
    <div>
      <div className="page-head">
        <div className="grow">
          <div className="page-head__title">
            Trip <span className="mono">{tripId}</span>
          </div>
          <div className="page-head__sub">
            {trip ? `${trip.person} · ${formatDate(trip.date)}` : 'Loading…'}
          </div>
        </div>
        <span style={{ display: 'inline-flex', gap: 6 }}>
          <RefreshButton onClick={() => setTick((t) => t + 1)} loading={loading} />
          <Link to="/hr/odometer" className="btn btn--ghost btn--sm">
            ← Odometer check
          </Link>
        </span>
      </div>

      {error && (
        <Alert tone="danger" title="Could not read this trip">
          {error}
        </Alert>
      )}
      {loading && !error && <Empty icon="◔" title="Reading trip…" />}

      {!loading && !error && trip && rates && (
        <>
          {isShared(trip) && (
            <div style={{ marginBottom: 14 }}>
              <Alert tone="info" title={`Shared trip — ${headcount(trip)} people`}>
                <b>{trip.person}</b> owns and claims this trip. Also travelling:{' '}
                <b>{trip.taggedReps.join(', ')}</b>. The cost is claimed once, in full, by the
                owner — it is never split. Per head that works out at{' '}
                <b>{money(costPerHead(trip, rates), 2)}</b>, shown for comparison only.
              </Alert>
            </div>
          )}

          {/*
            ERPNext stores the trip's mode and cost separately from its legs,
            and nothing keeps them in step. Editing a leg in the Desk leaves
            both stale — so the claim below is worked out from the legs, and
            the disagreement is stated rather than quietly resolved.
          */}
          {(primaryModeStale(trip) || storedCostStale(trip, rates)) && (
            <div style={{ marginBottom: 14 }}>
              <Alert tone="warn" title="ERPNext's trip-level figures are out of date">
                {primaryModeStale(trip) && (
                  <div>
                    The trip records <b>{trip.primaryMode}</b>, but its legs were driven by{' '}
                    <b>{displayMode(trip)}</b>.
                  </div>
                )}
                {storedCostStale(trip, rates) && (
                  <div>
                    It stores a travel cost of <b>{money(trip.estimatedCost, 2)}</b>; the legs at
                    today's rates come to <b>{money(travelClaim(trip, rates), 2)}</b>.
                  </div>
                )}
                <div style={{ marginTop: 6 }}>
                  Everything on this page is computed from the legs, which are the record of what
                  was actually driven. The stored values are what the mobile app and ERPNext
                  reports still show, so they are worth correcting there too.
                </div>
              </Alert>
            </div>
          )}

          <div className="tiles">
            {/*
              From the legs, like the claim beside it: the stored total still
              counts a leg with no start reading at its end reading, which the
              claim pays as 0 km.
            */}
            <Tile label="Distance" value={`${tripDistance(trip)} km`} foot={trip.costBasis ?? '—'} />
            <Tile label="Travel claim" value={money(travelClaim(trip, rates), 2)} foot="Legs × per-km rate" />
            <Tile label="Out of pocket" value={money(outOfPocket(trip), 2)} foot={`D.A ${money(dailyAllowance(trip), 0)} · bills ${money(billedExpenses(trip), 0)}`} />
            <Tile label="Total claim" value={money(tripClaim(trip, rates), 2)} tone="ok" foot="Travel + out of pocket" />
            <Tile label="Shop visits" value={String(visits.length)} foot="Checked in on this trip" />
            {/*
              How many GPS fixes the phone actually logged. This is the figure
              that decides whether the distance can be checked at all, so it
              belongs beside the money rather than buried below it.
            */}
            <Tile
              label="GPS points"
              value={String(track?.gpsPoints.length ?? 0)}
              tone={(track?.gpsPoints.length ?? 0) < 2 ? 'warn' : undefined}
              foot={
                (track?.gpsPoints.length ?? 0) < 2
                  ? 'Too few to trace'
                  : 'Logged during the trip'
              }
            />
          </div>

          <div className="cols cols--2" style={{ marginTop: 16 }}>
            <Card title="Trip" flush>
              <div className="scroll-x">
                <table className="table">
                  <tbody>
                    <Row label="Sales person" value={trip.person} />
                    <Row label="Date" value={formatDate(trip.date)} />
                    <Row label="Started" value={clockOf(trip.startTime)} />
                    <Row label="Finished" value={trip.endTime ? clockOf(trip.endTime) : '— still open'} />
                    <Row label="Mode travelled" value={displayMode(trip)} />
                    <Row label="Cost basis" value={trip.costBasis ?? '—'} />
                    <Row label="Status" value={trip.status} />
                    <Row label="Expense status" value={trip.expenseStatus ?? '—'} />
                    <Row label="Purpose" value={trip.purpose || '—'} />
                  </tbody>
                </table>
              </div>
            </Card>

            <Card title="Expenses" flush>
              {trip.expenses.length === 0 ? (
                <Empty icon="—" title="Nothing claimed out of pocket" />
              ) : (
                <div className="scroll-x">
                  <table className="table">
                    <thead>
                      <tr>
                        <th>Category</th>
                        <th className="right">Amount</th>
                        <th className="right">Approved</th>
                        {/* Only meaningful on a shared trip; on a solo one
                            there is one possible answer. */}
                        {shared && <th>Whose</th>}
                        <th>Bill</th>
                      </tr>
                    </thead>
                    <tbody>
                      {trip.expenses.map((e) => (
                        <tr key={e.id}>
                          <td>{e.category || e.expenseName || '—'}</td>
                          <td className="right num">{money(e.amount, 2)}</td>
                          <td className="right num">
                            {e.approvedAmount ? money(e.approvedAmount, 2) : <span className="dim">—</span>}
                          </td>
                          {shared && (
                            <td className={e.forPerson ? 'exp__owned' : 'dim'}>
                              {e.forPerson ?? 'Common to the trip'}
                            </td>
                          )}
                          <td>
                            {e.billPhoto ? (
                              <button
                                type="button"
                                className="odo__photo exp__billthumb"
                                onClick={() => setViewing(billView(e))}
                                aria-label={`View the bill for ${e.category}`}
                              >
                                {/* Private files come through Frappe on the same
                                    session cookie, so no extra auth is needed —
                                    same as the odometer photos below. */}
                                <img src={e.billPhoto} alt="" loading="lazy" />
                              </button>
                            ) : (
                              // "Claimed, no file" is worth saying out loud: the
                              // rep ticked that a bill exists and none arrived,
                              // which is a different problem from no bill at all.
                              <span className="dim">{e.hasBill ? 'claimed, no file' : '—'}</span>
                            )}
                          </td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
            </Card>
          </div>

          {/*
            The route, and what it can honestly say about the claim.
            Placed above the legs because the odometer figures below only mean
            something once you know where the rep actually went.
          */}
          <Card title="Route" className="mt-16">
            {!track ? (
              <Empty icon="—" title="No route could be assembled for this trip" />
            ) : geo.waypoints.length === 0 ? (
              <Empty icon="—" title="Nothing was recorded to plot">
                No punch-in fix, and none of the shops visited have coordinates on file.
              </Empty>
            ) : (
              <>
                <div className="tm__verdict">
                  <Badge tone={VERDICT[geo.check.verdict].tone}>
                    {VERDICT[geo.check.verdict].label}
                  </Badge>
                  <span className="small">{geo.check.note}</span>
                </div>

                <Suspense fallback={<Empty icon="◔" title="Loading the map…" />}>
                  <TripMap waypoints={geo.waypoints} onRoadDistance={setRoadKm} />
                </Suspense>

                {track.stops.length > 0 && (
                  <table className="table tm__stops">
                    <tbody>
                      {track.stops.map((s, i) => (
                        <tr key={s.visit.id}>
                          <td className="dim small" style={{ width: 28 }}>
                            {i + 1}
                          </td>
                          <td>
                            {s.name}
                            {s.area && <div className="dim small">{s.area}</div>}
                          </td>
                          <td className="num small">{s.visit.checkIn?.slice(11, 16) ?? '—'}</td>
                          <td className="small right" style={{ whiteSpace: 'nowrap' }}>
                            {/*
                              Where the phone was at check-in — the visit's own
                              location. The party's saved pin only when the
                              visit has none.
                            */}
                            {(() => {
                              const at = s.visit.checkInAt ?? s.place;
                              if (!at) return <span className="dim">no location</span>;
                              return (
                                <a
                                  href={mapsUrl(at)}
                                  target="_blank"
                                  rel="noreferrer"
                                  title={
                                    s.visit.checkInAt
                                      ? 'Where the rep checked in'
                                      : "The party's saved location — this visit recorded none"
                                  }
                                >
                                  Map ↗
                                </a>
                              );
                            })()}
                          </td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                )}
              </>
            )}
          </Card>

          {/*
            The raw GPS log.
            Shown so HR can see for themselves whether the phone was recording,
            rather than inferring it from a map that looks sparse. The gap
            columns are the point: two fixes three hours apart cannot describe
            what happened in between, however precise each one is.
          */}
          <Card
            title="GPS points logged"
            className="mt-16"
            flush
            actions={
              <Badge tone={gps.length >= 2 ? 'ok' : 'warn'}>
                {gps.length} {gps.length === 1 ? 'point' : 'points'}
              </Badge>
            }
          >
            {gps.length === 0 ? (
              <Empty icon="—" title="The phone logged no GPS points on this trip">
                Nothing can be verified against location for this trip. The claimed distance rests
                on the odometer photographs alone.
              </Empty>
            ) : (
              <>
                <div className="scroll-x">
                  <table className="table">
                    <thead>
                      <tr>
                        <th>#</th>
                        <th>Time</th>
                        <th>Coordinates</th>
                        <th className="right">Gap</th>
                        <th className="right">Moved</th>
                      </tr>
                    </thead>
                    <tbody>
                      {gps.map((g, i) => (
                        <tr key={`${g.latitude},${g.longitude},${i}`}>
                          <td className="dim small">{i + 1}</td>
                          <td className="num small">{g.at ? clockOf(g.at) : '—'}</td>
                          <td className="num small">
                            <a
                              href={`https://www.google.com/maps?q=${g.latitude},${g.longitude}`}
                              target="_blank"
                              rel="noreferrer"
                            >
                              {g.latitude.toFixed(5)}, {g.longitude.toFixed(5)}
                            </a>
                          </td>
                          <td className="right num small dim">{g.gapLabel}</td>
                          <td className="right num small dim">{g.movedLabel}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
                <p className="note" style={{ padding: '10px 12px 12px' }}>
                  {gps.length < 2 ? (
                    <>
                      A single fix records where the rep was at one moment. It cannot show a
                      journey, so no distance can be derived from it.
                    </>
                  ) : (
                    <>
                      These are samples, not a track — the app logs a fix occasionally rather than
                      continuously, so the straight lines between them are not the roads taken. The
                      route above is built from the shops checked in at, which is firmer evidence.
                    </>
                  )}
                </p>
              </>
            )}
          </Card>

          <Card title="Vehicle legs" flush className="mt-16">
            {trip.legs.length === 0 ? (
              <Empty icon="—" title="No vehicle legs on this trip" />
            ) : (
              <div className="scroll-x">
                <table className="table">
                  <thead>
                    <tr>
                      <th>Leg</th>
                      <th>Mode</th>
                      <th>Vehicle</th>
                      <th className="right">Start</th>
                      <th className="right">End</th>
                      <th>Odometer photos</th>
                      <th className="right">Distance</th>
                      <th className="right">Rate</th>
                      <th className="right">Claim</th>
                      <th>Verification</th>
                      <th />
                    </tr>
                  </thead>
                  <tbody>
                    {trip.legs.map((leg) => {
                      const reading = effectiveReading(leg);
                      return (
                        <tr key={leg.id}>
                          <td className="mono small">{leg.id}</td>
                          <td>{leg.mode}</td>
                          <td className="dim">{leg.vehicleNo || '—'}</td>
                          <td className="right num">{reading.start || '—'}</td>
                          <td className="right num">{reading.end || '—'}</td>
                          <td>
                            {leg.hasOdometer || leg.startOdometerPhoto || leg.endOdometerPhoto ? (
                              <span className="trip__odo">
                                <OdoThumb
                                  label="Start"
                                  src={leg.startOdometerPhoto}
                                  onOpen={(src) => setViewing(odoView(leg, 'start', src))}
                                />
                                <OdoThumb
                                  label="End"
                                  src={leg.endOdometerPhoto}
                                  // Not missing on a leg still running — just not taken yet.
                                  pending={!(leg.endOdometer > 0)}
                                  onOpen={(src) => setViewing(odoView(leg, 'end', src))}
                                />
                              </span>
                            ) : (
                              // Bus, taxi: a fare, not a dial.
                              <span className="dim">—</span>
                            )}
                          </td>
                          <td className="right num">
                            {legDistance(leg)} km
                            {isImplausible(leg) && ' ⚠'}
                          </td>
                          <td className="right num">{money(rateFor(leg.mode, rates), 2)}</td>
                          <td className="right num">{money(legClaim(leg, rates), 2)}</td>
                          <td>
                            {isImplausible(leg) ? (
                              <Badge tone="danger">impossible distance</Badge>
                            ) : awaitingCorrection(leg) ? (
                              <Badge tone="warn">awaiting reading</Badge>
                            ) : reading.corrected ? (
                              <Badge tone="ok">corrected by HR</Badge>
                            ) : (
                              <Badge tone="neutral">as entered</Badge>
                            )}
                          </td>
                          <td className="right">
                            <Button size="sm" variant="ghost" onClick={() => setChangingLeg(leg)}>
                              Change vehicle
                            </Button>
                          </td>
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              </div>
            )}

            {/*
              Shown even when nothing needs doing, because they are in the
              trip's attachments in ERPNext, and a photo visible there but not
              here reads as one the dashboard lost.
            */}
            {unlinked.length > 0 && (
              <div className="trip__unlinked">
                <p className="note">
                  {unlinked.length === 1
                    ? 'One more odometer photo is'
                    : `${unlinked.length} more odometer photos are`}{' '}
                  attached to this trip in ERPNext but not to any leg.{' '}
                  {recoverable ? (
                    <>
                      A leg is missing its photo — attach it on{' '}
                      <Link to="/hr/odometer">Odometer check</Link>.
                    </>
                  ) : (
                    'Every leg already has its own, so these are most likely retakes.'
                  )}
                </p>
                <span className="trip__odo">
                  {unlinked.map((p) => (
                    <OdoThumb
                      key={p.url}
                      label={`${p.slot === 'start' ? 'Start' : 'End'} ${clockOf(p.uploadedAt)}`}
                      src={p.url}
                      loose
                      onOpen={(src) =>
                        setViewing({
                          src,
                          title: `${p.slot === 'start' ? 'Start' : 'End'} odometer photo — not on any leg`,
                          detail: `uploaded ${formatDate(p.uploadedAt.slice(0, 10))} ${clockOf(p.uploadedAt)}`,
                        })
                      }
                    />
                  ))}
                </span>
              </div>
            )}
          </Card>

          {changingLeg && (
            <ChangeVehicleModal
              trip={trip}
              leg={changingLeg}
              rates={rates}
              onSaved={setTrip}
              onClose={() => setChangingLeg(null)}
            />
          )}

          <Card title="Shop visits" flush className="mt-16">
            {visits.length === 0 ? (
              <Empty icon="—" title="No shop visits recorded on this trip">
                A visit is created when a rep checks in at a lead or customer.
              </Empty>
            ) : (
              <div className="scroll-x">
                <table className="table">
                  <thead>
                    <tr>
                      <th>Visit</th>
                      <th>Lead / customer</th>
                      <th className="right">In</th>
                      <th className="right">Out</th>
                      <th className="right">Minutes</th>
                      <th>Purpose</th>
                    </tr>
                  </thead>
                  <tbody>
                    {visits.map((v) => (
                      <tr key={v.id}>
                        <td className="mono small">{v.id}</td>
                        <td className="small">{v.customerId || v.leadId || '—'}</td>
                        <td className="right num">{clockOf(v.checkIn)}</td>
                        <td className="right num">{clockOf(v.checkOut)}</td>
                        <td className="right num">{v.durationMinutes}</td>
                        <td className="dim small">{v.purpose || '—'}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </Card>
        </>
      )}

      {/*
        Full size, over the page, so HR keeps their place in the table. Closing
        on the backdrop and on Escape both, because a viewer that traps you is
        worse than a link that navigated away.
      */}
      {viewing && (
        <div
          className="lightbox"
          role="dialog"
          aria-modal="true"
          aria-label={viewing.title}
          onClick={() => setViewing(null)}
        >
          <div className="lightbox__inner" onClick={(e) => e.stopPropagation()}>
            <img src={viewing.src} alt={viewing.title} />
            <div className="lightbox__bar">
              <span className="grow">
                <b>{viewing.title}</b>
                {viewing.detail && <span className="dim small"> · {viewing.detail}</span>}
              </span>
              <a href={viewing.src} target="_blank" rel="noreferrer" className="small">
                Open original
              </a>
              <Button size="sm" onClick={() => setViewing(null)}>
                Close
              </Button>
            </div>
          </div>
        </div>
      )}
    </div>
  );
}

function billView(e: TripExpense): Viewing {
  return {
    src: e.billPhoto ?? '',
    title: e.category || e.expenseName || 'Bill',
    detail:
      `claimed ${money(e.amount, 2)}` +
      (e.approvedAmount ? ` · approved ${money(e.approvedAmount, 2)}` : ''),
  };
}

/** The dial, captioned with what the rep typed — the figure it is evidence for. */
function odoView(leg: TripLeg, side: 'start' | 'end', src: string): Viewing {
  const typed = side === 'start' ? leg.startOdometer : leg.endOdometer;
  const reading = effectiveReading(leg);
  const used = side === 'start' ? reading.start : reading.end;
  return {
    src,
    title: `${side === 'start' ? 'Start' : 'End'} odometer — ${leg.id}`,
    detail:
      `rep typed ${typed || '—'}` + (reading.corrected && used !== typed ? ` · HR corrected to ${used}` : ''),
  };
}

/**
 * One odometer photo as a thumbnail that enlarges, captioned with its side.
 *
 * `pending` is an end photo on a leg still running: not missing, only not
 * taken yet, so it does not get the "none" that reads as a problem. `loose`
 * is a photo on the trip but on no leg, dashed as on Odometer check so it
 * never reads as a leg's own evidence.
 */
function OdoThumb({
  label,
  src,
  pending,
  loose,
  onOpen,
}: {
  label: string;
  src?: string;
  pending?: boolean;
  loose?: boolean;
  onOpen: (src: string) => void;
}) {
  return (
    <figure className={loose ? 'is-loose' : undefined}>
      {src ? (
        <button
          type="button"
          className="odo__photo exp__billthumb"
          onClick={() => onOpen(src)}
          aria-label={`View the ${label.toLowerCase()} odometer photo`}
        >
          <img src={src} alt="" loading="lazy" />
        </button>
      ) : (
        <span className="trip__nophoto">{pending ? 'not yet' : 'no photo'}</span>
      )}
      <figcaption>{label}</figcaption>
    </figure>
  );
}

function Row({ label, value }: { label: string; value: string }) {
  return (
    <tr>
      <td className="dim" style={{ width: 150 }}>
        {label}
      </td>
      <td>{value}</td>
    </tr>
  );
}
