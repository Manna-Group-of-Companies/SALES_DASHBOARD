/**
 * A leg's kilometres from its odometer readings — read from the shared
 * fixture the phone's suite reads too.
 *
 * TRP-01152 is why: a leg saved with a blank start reading and ended at 3907
 * was paid as 3,907 km by both apps.
 */

import { describe, expect, it } from 'vitest';
import fixture from '../../../../shared/fixtures/leg_distance.json';
import { legDistance, missingStartReading, needsCheck } from '../trips';
import type { TripLeg } from '../types';

function leg(c: { has_odometer: number; start: number; end: number; stored_km: number }): TripLeg {
  return {
    id: 'L1',
    mode: c.has_odometer ? 'Own Vehicle' : 'Mixed',
    hasOdometer: c.has_odometer === 1,
    startOdometer: c.start,
    endOdometer: c.end,
    distanceKm: c.stored_km,
    notVerified: false,
    actualStartOdometer: 0,
    actualEndOdometer: 0,
    claimedAmount: 0,
    approvedAmount: 0,
  };
}

describe('leg distance, from the readings', () => {
  for (const c of fixture.cases) {
    it(c.why, () => {
      expect(legDistance(leg(c))).toBe(c.expect_km);
    });
  }
});

describe('a leg with no start reading', () => {
  const trp01152 = leg({ has_odometer: 1, start: 0, end: 3907, stored_km: 3907 });

  it('is flagged for HR to check', () => {
    expect(missingStartReading(trp01152)).toBe(true);
    expect(needsCheck(trp01152)).toBe(true);
  });

  it('pays the real distance once HR reads the start off the photo', () => {
    expect(legDistance({ ...trp01152, actualStartOdometer: 3901, actualEndOdometer: 3907 })).toBe(6);
    expect(missingStartReading({ ...trp01152, actualStartOdometer: 3901, actualEndOdometer: 3907 })).toBe(false);
  });

  it('a running leg is not flagged; it has a start and no end yet', () => {
    expect(missingStartReading(leg({ has_odometer: 1, start: 3901, end: 0, stored_km: 0 }))).toBe(false);
  });
});
