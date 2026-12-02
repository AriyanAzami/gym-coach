/* All numbers below are fabricated. */
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { deloadDue, nextTarget } from '../app/js/engine.js';

const rules = {
  units: { weight: 'lb', body: 'kg' },
  progression: {
    scheme: 'double',
    increments: { barbell: 5, dumbbell: 5, machine: 10, cable: 5 },
    increment_unit: 'lb',
    most_recent_entry_decides: true,
    partials_count: false,
  },
  stall: {
    sessions_to_trigger: 3,
    floor_miss_sessions: 2,
    interventions: ['move_earlier', 'lengthen_rest', 'add_set'],
  },
  session: { rest_s: { compound: 120, isolation: 60 } },
  opener: { policy: 'conservative', label: 'first exposure', fraction_of_similar: 0.7 },
  deload: {
    triggers: { stalled_exercises: 2, effort_above: 10, effort_trend: { sessions: 3, lifts_down: 2 } },
    backstop_weeks: 10,
    set_factor: 0.5,
  },
};

const slot = { position: 0, sets: 3, rep_min: 8, rep_max: 10, rest_s: 120 };
const press = {
  id: 'ex-press', name: 'Press', equipment: 'machine',
  increment: null, unit: null, load_mode: 'total', primary_muscle: 'chest',
};
const state = (extra = {}) => ({
  exercise_id: press.id,
  last_weight: 100, last_unit: 'lb',
  last_reps: [8, 8, 6], last_full_reps: [8, 8, 6], last_sets: 3,
  last_date: '2026-10-28',
  sessions_since_change: 1, stall_count: 0, floor_miss_count: 0, last_weight_delta: 0,
  ...extra,
});
const target = (s) => nextTarget({ slot, exercise: press, similar: [], rules, state: s });

test('floor misses at the trigger carry the first intervention even with no repeated pattern', () => {
  assert.equal(target(state({ floor_miss_count: 2 })).label, 'move_earlier');
});

test('floor misses past the trigger step through the interventions', () => {
  assert.equal(target(state({ floor_miss_count: 3 })).label, 'lengthen_rest');
});

test('one floor miss is below the trigger', () => {
  assert.equal(target(state({ floor_miss_count: 1 })).label ?? null, null);
});

test('the larger of the two stall measures wins', () => {
  assert.equal(target(state({ stall_count: 4, floor_miss_count: 2 })).label, 'lengthen_rest');
});

test('without floor_miss_sessions in the rules, floor misses are ignored', () => {
  const r = structuredClone(rules);
  delete r.stall.floor_miss_sessions;
  const t = nextTarget({ slot, exercise: press, similar: [], rules: r, state: state({ floor_miss_count: 5 }) });
  assert.equal(t.label ?? null, null);
});

const lift = (name, extra = {}) => ({ exercise_id: name, name, active: true, stall_count: 0, floor_miss_count: 0, last_weight_delta: 0, ...extra });
const sess = (date, effort) => ({ date, kind: 'training', status: 'done', effort_1_10: effort });
const call = (over = {}) => deloadDue({
  liftState: [], sessions: [], activeBlock: { id: 'b', starts_on: '2026-11-01' }, rules, today: '2026-11-13', ...over,
});

test('floor-missing lifts count toward the stalled_exercises trigger', () => {
  const r = call({ liftState: [lift('A', { floor_miss_count: 2 }), lift('B', { floor_miss_count: 3 })] });
  assert.deepEqual(r.reasons.map((x) => x.code), ['stalls']);
});

test('rising effort with enough lifts down fires the effort trend', () => {
  const r = call({
    sessions: [sess('2026-11-10', 9), sess('2026-11-07', 8), sess('2026-11-04', 7)],
    liftState: [lift('A', { last_weight_delta: -5 }), lift('B', { last_weight_delta: -10 }), lift('C')],
  });
  assert.deepEqual(r.reasons.map((x) => x.code), ['effort_trend']);
  assert.match(r.reasons[0].text, /7 to 9/);
  assert.match(r.reasons[0].text, /2 lifts/);
});

test('rising effort while loads hold does not fire', () => {
  const r = call({
    sessions: [sess('2026-11-10', 9), sess('2026-11-07', 8), sess('2026-11-04', 7)],
    liftState: [lift('A', { last_weight_delta: -5 }), lift('B', { last_weight_delta: 5 })],
  });
  assert.equal(r.due, false);
});

test('flat or falling effort does not fire even with lifts down', () => {
  const down = [lift('A', { last_weight_delta: -5 }), lift('B', { last_weight_delta: -5 })];
  assert.equal(call({ liftState: down, sessions: [sess('2026-11-10', 8), sess('2026-11-07', 8), sess('2026-11-04', 8)] }).due, false);
  assert.equal(call({ liftState: down, sessions: [sess('2026-11-10', 7), sess('2026-11-07', 8), sess('2026-11-04', 9)] }).due, false);
});

test('too few logged efforts for the window does not fire', () => {
  const down = [lift('A', { last_weight_delta: -5 }), lift('B', { last_weight_delta: -5 })];
  assert.equal(call({ liftState: down, sessions: [sess('2026-11-10', 9), sess('2026-11-07', 7)] }).due, false);
});

test('inactive lifts do not count as down', () => {
  const r = call({
    sessions: [sess('2026-11-10', 9), sess('2026-11-07', 8), sess('2026-11-04', 7)],
    liftState: [lift('A', { last_weight_delta: -5 }), lift('B', { last_weight_delta: -5, active: false })],
  });
  assert.equal(r.due, false);
});

test('rules without effort_trend behave as before', () => {
  const r = structuredClone(rules);
  delete r.deload.triggers.effort_trend;
  const out = deloadDue({
    liftState: [lift('A', { last_weight_delta: -5 }), lift('B', { last_weight_delta: -5 })],
    sessions: [sess('2026-11-10', 9), sess('2026-11-07', 8), sess('2026-11-04', 7)],
    activeBlock: { id: 'b', starts_on: '2026-11-01' }, rules: r, today: '2026-11-13',
  });
  assert.equal(out.due, false);
});
