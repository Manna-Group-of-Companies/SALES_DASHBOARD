/**
 * The plant screen (3 Dec 2026) — a display on the factory floor showing the
 * approved orders as they come in, laid out by delivery day, each with its
 * status. The rules are in `domain/plantBoard.ts`.
 *
 * Built to be left running: it has no sidebar, re-reads every minute, marks
 * an order NEW for three hours after it first reaches the screen, can chime
 * when one arrives, and can scroll itself when the board is longer than the
 * display. Nothing on it can be clicked into a decision — it only shows.
 *
 * Opened at /plant by a production login; the unit defaults to that login's
 * own (`User.custom_production_company`), else Manna Treads.
 */

import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { Link } from 'react-router-dom';
import { Api } from '@/api/client';
import { UNITS } from '@/api/endpoints';
import { frappeToday, serverNow } from '@/domain/serverClock';
import {
  isNew,
  noteSeen,
  NEW_FOR_MS,
  PLANT_STATUS_LABEL,
  PLANT_STATUS_TONE,
  plantCounts,
  plantGroups,
  sapNumbers,
  dayLabel,
  type PlantOrder,
} from '@/domain/plantBoard';
import { useAppSelector } from '@/store/hooks';
import { selectUser } from '@/store/selectors';
import logo from '@/assets/manna-logo-white.png';
import './plantBoard.css';

const REFRESH_MS = 60_000;

const store = {
  get(key: string): string | null {
    try {
      return window.localStorage.getItem(key);
    } catch {
      return null;
    }
  },
  set(key: string, value: string) {
    try {
      window.localStorage.setItem(key, value);
    } catch {
      /* private window or blocked storage: the screen still works, it just forgets */
    }
  },
};

const seenKey = (unit: string) => `manna.plant.seen.${unit || 'all'}`;

function readSeen(unit: string): Record<string, number> | null {
  const raw = store.get(seenKey(unit));
  if (!raw) return null;
  try {
    const v = JSON.parse(raw) as unknown;
    return v && typeof v === 'object' ? (v as Record<string, number>) : null;
  } catch {
    return null;
  }
}

/** Two short rising tones. Needs a click on the page first (browser rule), which the Sound button is. */
function chime(ctx: AudioContext | null) {
  if (!ctx) return;
  const t = ctx.currentTime;
  [660, 880].forEach((hz, i) => {
    const osc = ctx.createOscillator();
    const gain = ctx.createGain();
    osc.frequency.value = hz;
    gain.gain.setValueAtTime(0.0001, t + i * 0.25);
    gain.gain.exponentialRampToValueAtTime(0.3, t + i * 0.25 + 0.02);
    gain.gain.exponentialRampToValueAtTime(0.0001, t + i * 0.25 + 0.22);
    osc.connect(gain).connect(ctx.destination);
    osc.start(t + i * 0.25);
    osc.stop(t + i * 0.25 + 0.24);
  });
}

const hhmm = (d: Date) => d.toLocaleTimeString('en-IN', { hour: '2-digit', minute: '2-digit' });

const fmtWeight = (n: number) => (Number.isInteger(n) ? String(n) : n.toFixed(1));

export function PlantBoardPage() {
  const user = useAppSelector(selectUser);
  const [unit, setUnit] = useState<string>(() => {
    const saved = store.get('manna.plant.unit');
    if (saved !== null && (saved === '' || (UNITS as readonly string[]).includes(saved))) return saved;
    const own = user?.productionUnit ?? '';
    return (UNITS as readonly string[]).includes(own) ? own : 'Manna Treads';
  });
  const [orders, setOrders] = useState<PlantOrder[]>([]);
  const [seen, setSeen] = useState<Record<string, number>>({});
  const [loadedAt, setLoadedAt] = useState<Date | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [loading, setLoading] = useState(true);
  const [now, setNow] = useState(() => Date.now());
  const [sound, setSound] = useState(() => store.get('manna.plant.sound') === '1');
  const [autoScroll, setAutoScroll] = useState(() => store.get('manna.plant.scroll') === '1');
  const audio = useRef<AudioContext | null>(null);
  const seenRef = useRef<Record<string, number> | null>(null);
  const soundRef = useRef(sound);
  soundRef.current = sound;

  const load = useCallback(async () => {
    try {
      const list = await Api.production.listPlantBoard(unit || undefined);
      const today = frappeToday();
      const stamp = serverNow().getTime();
      const prev = seenRef.current ?? readSeen(unit);
      const { seen: next, arrived } = noteSeen(prev ?? {}, list, stamp, today, prev === null);
      seenRef.current = next;
      store.set(seenKey(unit), JSON.stringify(next));
      setSeen(next);
      setOrders(list);
      setLoadedAt(new Date());
      setNow(stamp);
      setError(null);
      if (arrived.length && soundRef.current) chime(audio.current);
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Could not read the orders.');
    } finally {
      setLoading(false);
    }
  }, [unit]);

  useEffect(() => {
    seenRef.current = null;
    setLoading(true);
    setOrders([]);
    void load();
    const id = window.setInterval(() => void load(), REFRESH_MS);
    const onVisible = () => {
      if (document.visibilityState === 'visible') void load();
    };
    document.addEventListener('visibilitychange', onVisible);
    return () => {
      window.clearInterval(id);
      document.removeEventListener('visibilitychange', onVisible);
    };
  }, [load]);

  // The clock, and NEW marks expiring, between reads.
  useEffect(() => {
    const id = window.setInterval(() => setNow(serverNow().getTime()), 20_000);
    return () => window.clearInterval(id);
  }, []);

  // Scroll a board longer than the display: down slowly, a pause, back to the top.
  useEffect(() => {
    if (!autoScroll) return;
    let pauseUntil = Date.now() + 4000;
    const id = window.setInterval(() => {
      if (Date.now() < pauseUntil) return;
      const max = document.documentElement.scrollHeight - window.innerHeight;
      if (max <= 4) return;
      if (window.scrollY >= max - 2) {
        pauseUntil = Date.now() + 6000;
        window.setTimeout(() => window.scrollTo({ top: 0, behavior: 'smooth' }), 5000);
        return;
      }
      window.scrollBy(0, 1);
    }, 40);
    return () => window.clearInterval(id);
  }, [autoScroll]);

  // Today on the server's clock, once a response has set it. Read each render,
  // so the board rolls over at midnight without a reload.
  const today = loadedAt ? frappeToday() : '';
  const groups = useMemo(() => (today ? plantGroups(orders, today, seen) : []), [orders, today, seen]);
  const counts = useMemo(() => plantCounts(groups, seen, now, today), [groups, seen, now, today]);

  const toggleSound = () => {
    const on = !sound;
    if (on && !audio.current) {
      const Ctx = window.AudioContext ?? (window as unknown as { webkitAudioContext?: typeof AudioContext }).webkitAudioContext;
      audio.current = Ctx ? new Ctx() : null;
    }
    if (on) chime(audio.current);
    setSound(on);
    store.set('manna.plant.sound', on ? '1' : '0');
  };

  const toggleScroll = () => {
    setAutoScroll((v) => {
      store.set('manna.plant.scroll', v ? '0' : '1');
      return !v;
    });
  };

  const fullScreen = () => {
    if (document.fullscreenElement) void document.exitFullscreen();
    else void document.documentElement.requestFullscreen?.().catch(() => undefined);
  };

  const clock = new Date(now);
  const tiles: { label: string; value: number; tone?: string }[] = [
    { label: 'New', value: counts.fresh, tone: 'new' },
    { label: 'Overdue', value: counts.overdue, tone: counts.overdue ? 'bad' : undefined },
    { label: 'Due today', value: counts.dueToday },
    { label: 'Tomorrow', value: counts.dueTomorrow },
    { label: 'This week', value: counts.thisWeek },
    { label: 'Next week', value: counts.nextWeek },
  ];

  return (
    <div className="plant">
      <header className="plant__head">
        <img src={logo} alt="Manna" className="plant__logo" />
        <div className="plant__title">
          <div className="plant__name">{unit || 'All units'}</div>
          <div className="plant__sub">Approved orders by delivery date</div>
        </div>
        <div className="plant__clock">
          <div className="plant__time">{hhmm(clock)}</div>
          <div className="plant__date">{today ? dayLabel(today) : ''}</div>
        </div>
      </header>

      <div className="plant__bar">
        <select
          className="plant__select"
          value={unit}
          onChange={(e) => {
            setUnit(e.target.value);
            store.set('manna.plant.unit', e.target.value);
          }}
          aria-label="Unit"
        >
          <option value="">All units</option>
          {UNITS.map((u) => (
            <option key={u} value={u}>
              {u}
            </option>
          ))}
        </select>
        <span className="plant__updated">
          {loadedAt ? `Updated ${hhmm(loadedAt)} · every minute` : 'Loading…'}
        </span>
        <span className="grow" />
        <button type="button" className={`plant__btn ${sound ? 'is-on' : ''}`} onClick={toggleSound}>
          Sound {sound ? 'on' : 'off'}
        </button>
        <button type="button" className={`plant__btn ${autoScroll ? 'is-on' : ''}`} onClick={toggleScroll}>
          Auto-scroll {autoScroll ? 'on' : 'off'}
        </button>
        <button type="button" className="plant__btn" onClick={fullScreen}>
          Full screen
        </button>
        <Link className="plant__btn" to="/production">
          Exit
        </Link>
      </div>

      {error && (
        <div className="plant__error" role="alert">
          Could not refresh: {error}
          {loadedAt ? ` — showing the orders as at ${hhmm(loadedAt)}.` : ''}
        </div>
      )}

      <div className="plant__tiles">
        {tiles.map((t) => (
          <div key={t.label} className={`plant__tile ${t.tone && t.value ? `is-${t.tone}` : ''}`}>
            <div className="plant__tilenum">{t.value}</div>
            <div className="plant__tilelabel">{t.label}</div>
          </div>
        ))}
      </div>

      {loading && !orders.length && <div className="plant__empty">Loading orders…</div>}
      {!loading && !error && groups.length === 0 && (
        <div className="plant__empty">No approved orders waiting.</div>
      )}

      {groups.map((g) => (
        <section key={g.key} className={`plant__group is-${g.kind}`}>
          <div className="plant__ghead">
            <span className="plant__gtitle">{g.title}</span>
            {g.date && <span className="plant__gdate">{g.date}</span>}
            {g.week && <span className="plant__gweek">{g.week}</span>}
            <span className="grow" />
            <span className="plant__gcount">
              {g.open} to go{g.orders.length > g.open ? ` · ${g.orders.length - g.open} done` : ''}
            </span>
          </div>

          <div className="plant__cards">
            {g.orders.map(({ order: o, status }) => {
              const fresh = isNew(o.id, seen, now);
              const tone = PLANT_STATUS_TONE[status];
              const sap = sapNumbers(o);
              const kg = (o.lines ?? []).filter((l) => l.unit === 'kg').reduce((s, l) => s + l.weight, 0);
              return (
                <article
                  key={o.id}
                  className={`plant__card tone-${tone} ${fresh ? 'is-new' : ''}`}
                  title={fresh ? `New — first seen within the last ${NEW_FOR_MS / 3600_000} hours` : undefined}
                >
                  <div className="plant__ctop">
                    <span className="plant__cust">{o.customerName || 'Customer not set'}</span>
                    {fresh && <span className="plant__tag is-new">NEW</span>}
                    {o.changedAfterApproval && !(tone === 'done' || tone === 'off') && (
                      <span className="plant__tag is-bad">CHANGED</span>
                    )}
                    <span className="grow" />
                    <span className={`plant__status tone-${tone}`}>{PLANT_STATUS_LABEL[status]}</span>
                  </div>
                  <div className="plant__cmeta">
                    Rep <b>{o.rep || 'not set'}</b> · {o.route}
                    {g.kind === 'overdue' && o.deliveryDate && <> · due {dayLabel(o.deliveryDate)}</>}
                  </div>
                  {o.lines === null ? (
                    <div className="plant__cnote">Items not read yet — retrying</div>
                  ) : (
                    <ul className="plant__lines">
                      {o.lines.map((l, i) => (
                        <li key={i}>
                          <span className="plant__item">{l.itemName}</span>
                          <span className="plant__qty">
                            {l.packs && <b>{l.packs}</b>}
                            {l.packs && l.weight ? ' · ' : ''}
                            {l.weight ? `${fmtWeight(l.weight)} ${l.unit}` : ''}
                          </span>
                          {l.packingNote && <span className="plant__pack">{l.packingNote}</span>}
                        </li>
                      ))}
                    </ul>
                  )}
                  <div className="plant__cfoot">
                    {sap && <b className="plant__sapno">SAP {sap}</b>}
                    <span className="mono">{o.id}</span>
                    <span className="grow" />
                    {kg > 0 && <span>{fmtWeight(kg)} kg total</span>}
                  </div>
                </article>
              );
            })}
          </div>
        </section>
      ))}
    </div>
  );
}
