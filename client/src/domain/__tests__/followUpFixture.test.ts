/**
 * The GM's follow-up, held to `shared/fixtures/follow_up.json` — the same
 * cases the phone's suite reads (app/test/follow_up_test.dart), so an order
 * sits in the same pile and tells the same story on both.
 */

import { describe, expect, it } from 'vitest';
import fixture from '../../../../shared/fixtures/follow_up.json';
import { FOLLOW_UP_BUCKETS, FOLLOW_UP_LABEL, followUpBucket, followUpTimeline } from '../followUp';

type Cond = {
  condition?: string;
  due_date?: string | null;
  set_by?: string;
  set_on?: string;
  response?: string;
  responded_on?: string;
  status: string;
  close_note?: string;
  closed_by?: string;
  closed_on?: string;
};
type Comment = { author: string; author_role: string; comment: string; posted_on: string };

const today = new Date(`${fixture.today}T09:00:00`);

describe('which pile an approved order sits in (follow_up.json)', () => {
  it('the piles come in the same order, under the same names', () => {
    expect(FOLLOW_UP_BUCKETS).toEqual(fixture.buckets.order);
    expect(FOLLOW_UP_LABEL).toEqual(fixture.buckets.labels);
  });
  for (const c of fixture.buckets.cases) {
    it(c.why, () => {
      const conditions = (c.conditions as Cond[]).map((k) => ({ status: k.status, dueDate: k.due_date }));
      expect(followUpBucket({ poStatus: c.po_status, conditions, today })).toBe(c.expect);
    });
  }
});

describe("the order's history (follow_up.json)", () => {
  const b = fixture.timeline.base;
  for (const c of fixture.timeline.cases) {
    it(c.why, () => {
      const t = followUpTimeline({
        rep: b.rep,
        placedAt: b.placed_at,
        commitment: b.commitment,
        gmApprovedBy: b.gm_approved_by,
        gmApprovedOn: b.gm_approved_on,
        comments: (c.comments as Comment[]).map((m) => ({
          author: m.author,
          authorRole: m.author_role,
          comment: m.comment,
          postedOn: m.posted_on,
        })),
        conditions: (c.conditions as Cond[]).map((k) => ({
          condition: k.condition ?? '',
          dueDate: k.due_date ?? undefined,
          setBy: k.set_by,
          setOn: k.set_on,
          response: k.response,
          respondedOn: k.responded_on,
          status: k.status,
          closeNote: k.close_note,
          closedBy: k.closed_by,
          closedOn: k.closed_on,
        })),
      });
      const x = c as {
        expect_kinds?: string[];
        expect_texts?: Record<string, string[]>;
        expect_last?: { kind: string; who: string; text: string };
      };
      if (x.expect_kinds) expect(t.map((e) => e.kind)).toEqual(x.expect_kinds);
      for (const [kind, texts] of Object.entries(x.expect_texts ?? {})) {
        expect(t.filter((e) => e.kind === kind).map((e) => e.text)).toEqual(texts);
      }
      if (x.expect_last) expect(t[t.length - 1]).toMatchObject(x.expect_last);
    });
  }
});
