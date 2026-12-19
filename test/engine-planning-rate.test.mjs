/* All dates and counts below are fabricated. */
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { planningRate } from '../app/js/engine.js';

const done = (date) => ({ date, kind: 'training', status: 'done' });
const today = '2026-03-01';
// 28 days before 2026-03-01: 2026-02-01 to 2026-02-28.
const eightSessions = ['02-02', '02-05', '02-09', '02-12', '02-16', '02-19', '02-23', '02-26']
  .map((d) => done(`2026-${d}`));

test('with no windows the rate is sessions over the last four weeks', () => {
  const r = planningRate({ sessions: eightSessions, availability: [], today });
  assert.equal(r.observed, 2);
  assert.equal(r.rate, 2);
  assert.equal(r.cap, null);
});

test('days inside a no-training window are taken out of the denominator, not counted as missed', () => {
  const sessions = eightSessions.filter((s) => s.date < '2026-02-15');
  const availability = [{ starts_on: '2026-02-15', ends_on: '2026-02-28', sessions_per_week: null }];
  const r = planningRate({ sessions, availability, today });
  // 4 sessions in the 14 trainable days = 2 a week
  assert.equal(r.observed, 2);
});

test('a break covering almost the whole window leaves no observed rate rather than a tiny one', () => {
  const availability = [{ starts_on: '2026-02-03', ends_on: '2026-02-28', sessions_per_week: null }];
  const r = planningRate({ sessions: [done('2026-02-02')], availability, today });
  assert.equal(r.observed, null);
  assert.equal(r.rate, null);
});

test('an upcoming window with fewer sessions caps the rate the plan is judged at', () => {
  const availability = [{ starts_on: '2026-03-05', ends_on: '2026-03-20', sessions_per_week: 1.5 }];
  const r = planningRate({ sessions: eightSessions, availability, today });
  assert.equal(r.cap, 1.5);
  assert.equal(r.rate, 1.5);
});

test('skipped and planned sessions do not count', () => {
  const sessions = [...eightSessions, { date: '2026-02-27', kind: 'training', status: 'planned' }, { date: '2026-02-27', kind: 'rest', status: 'done' }];
  assert.equal(planningRate({ sessions, availability: [], today }).observed, 2);
});

test('without a date there is nothing to compute', () => {
  assert.equal(planningRate({ sessions: eightSessions, availability: [], today: null }), null);
});
