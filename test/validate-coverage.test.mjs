/* Every plan and number below is fabricated. */
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { validateBlock } from '../coach/validate.mjs';

const baseRules = JSON.parse(readFileSync('supabase/seed/rules.example.json', 'utf8'));

const EXERCISES = [
  { id: 'e1', name: 'Row', primary_muscle: 'back', secondary_muscles: [], equipment: 'cable', movement_tags: [] },
  { id: 'e2', name: 'Bench press', primary_muscle: 'chest', secondary_muscles: [], equipment: 'barbell', movement_tags: [] },
  { id: 'e3', name: 'Leg press', primary_muscle: 'legs', secondary_muscles: [], equipment: 'machine', movement_tags: [] },
];

const rules = (over) => {
  const r = structuredClone(baseRules);
  r.volume.min_weekly_sets = { default: 0, by_muscle: {} };
  r.priority = ['back', 'chest', 'shoulders', 'legs', 'arms', 'core'];
  r.volume.priority_enforcement = 'warn';
  Object.assign(r, over);
  return r;
};

const coverage = { groups: { lower: { muscles: ['legs'], min_weekly_sets: 6, min_weekly_frequency: 1 } } };

const slot = (position, exercise, sets = 4) => ({
  position, exercise, sets, rep_min: 8, rep_max: 12, rest_s: 120,
});

const plan = (days) => ({ name: 'Test block', rationale: 'r', days });
const upperOnly = () => plan([
  { day_index: 0, name: 'Upper A', slots: [slot(0, 'Row'), slot(1, 'Bench press')] },
  { day_index: 1, name: 'Upper B', slots: [slot(0, 'Bench press'), slot(1, 'Row')] },
]);
const fullBody = () => plan([
  { day_index: 0, name: 'Full A', slots: [slot(0, 'Row'), slot(1, 'Leg press')] },
  { day_index: 1, name: 'Full B', slots: [slot(0, 'Bench press'), slot(1, 'Leg press')] },
]);

const ctx = (r) => ({ rules: r, exercises: EXERCISES, training_rate: { per_week_4w: 2 } });

test('an all-upper plan fails when the rules require a lower-body group', () => {
  const failures = validateBlock(upperOnly(), ctx(rules({ coverage })));
  assert.ok(failures.some((f) => /Coverage: lower/.test(f) && /0 direct sets/.test(f)), failures.join('\n'));
  assert.ok(failures.some((f) => /Coverage: lower/.test(f) && /0 sessions/.test(f)), failures.join('\n'));
});

test('a plan that trains every required group passes the coverage gate', () => {
  assert.deepEqual(validateBlock(fullBody(), ctx(rules({ coverage }))), []);
});

test('a deload scales the set floor but not the frequency floor', () => {
  const p = fullBody();
  p.deload = true;
  p.days.forEach((d) => d.slots.forEach((s) => { s.sets = 2; }));
  // legs: 4 sets per cycle at 2 a week over 2 days = 4, floor 6 * 0.5 = 3
  assert.deepEqual(validateBlock(p, ctx(rules({ coverage }))), []);
});

test('without coverage rules the plan passes but a note asks the rationale to cover every region', () => {
  const warnings = [];
  const r = rules({});
  delete r.coverage;
  assert.deepEqual(validateBlock(upperOnly(), ctx(r), warnings), []);
  assert.ok(warnings.some((w) => /rules\.coverage/.test(w)), warnings.join('\n'));
});

test('day indexes must run 0, 1, 2 with no gaps, or the rotation skips a day', () => {
  const p = fullBody();
  p.days[1].day_index = 2;
  const failures = validateBlock(p, ctx(rules({ coverage })));
  assert.ok(failures.some((f) => /day_index/.test(f) && /0 to 1/.test(f)), failures.join('\n'));
});
