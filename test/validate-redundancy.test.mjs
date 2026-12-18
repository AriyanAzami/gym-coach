/* Every plan and number below is fabricated. */
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { validateBlock } from '../coach/validate.mjs';

const seedRules = JSON.parse(readFileSync('supabase/seed/rules.example.json', 'utf8'));

const EXERCISES = [
  { id: 'px-1', name: 'Cable raise', primary_muscle: 'shoulders', secondary_muscles: [], equipment: 'cable', movement_tags: ['pattern:lateral_raise'] },
  { id: 'px-2', name: 'Dumbbell raise', primary_muscle: 'shoulders', secondary_muscles: [], equipment: 'dumbbell', movement_tags: ['pattern:lateral_raise'] },
  { id: 'px-3', name: 'Row machine', primary_muscle: 'back', secondary_muscles: [], equipment: 'machine', movement_tags: ['pattern:horizontal_pull'] },
];

const slot = (position, exercise, over = {}) => ({
  position, exercise, sets: 3, rep_min: 8, rep_max: 12, rest_s: 60,
  non_negotiable: false, cut_order: null, notes: null, ...over,
});

const plan = (first = {}, second = {}) => ({
  name: 'Fabricated block',
  rationale: 'Fabricated.',
  days: [
    { day_index: 0, name: 'A', slots: [slot(0, 'Cable raise', first), slot(1, 'Row machine')] },
    { day_index: 1, name: 'B', slots: [slot(0, 'Dumbbell raise', second)] },
  ],
});

const context = (patch = () => {}) => {
  const rules = structuredClone(seedRules);
  rules.redundancy = { max_exercises_per_pattern: 1 };
  rules.priority = ['back', 'shoulders'];
  delete rules.coverage;
  rules.volume.min_weekly_sets = { default: 0, by_muscle: {} };
  rules.volume.priority_tolerance = 1;
  patch(rules);
  return { rules, exercises: structuredClone(EXERCISES), training_rate: { per_week_4w: 2 } };
};

const failures = (p, ctx = context(), warnings = []) => validateBlock(p, ctx, warnings).join('\n');

test('two different exercises, one muscle and pattern, fail even on different days', () => {
  assert.match(failures(plan()), /Redundancy: Cable raise and Dumbbell raise/);
});

test('the same exercise on two days is frequency, not redundancy', () => {
  const p = plan();
  p.days[1].slots[0].exercise = 'Cable raise';
  assert.doesNotMatch(failures(p), /Redundancy/);
});

test('redundancy passes when every exercise in the group is justified', () => {
  const p = plan({ justification: 'Constant tension.' }, { justification: 'Heavier overload.' });
  assert.doesNotMatch(failures(p), /Redundancy/);
});

test('one unjustified exercise in the group is still redundant', () => {
  assert.match(failures(plan({ justification: 'Constant tension.' })), /Redundancy/);
});

test('redundancy is off when the rules do not ask for it', () => {
  const ctx = context((r) => { delete r.redundancy; });
  assert.doesNotMatch(failures(plan(), ctx), /Redundancy|pattern:/);
});

test('with redundancy on, an exercise without a pattern tag fails', () => {
  const ctx = context();
  ctx.exercises[2].movement_tags = [];
  assert.match(failures(plan(), ctx), /exactly one movement tag starting with "pattern:"/);
});

test('an out-of-order priority fails by default and only warns when the rules say warn', () => {
  const p = plan();
  p.days[1].slots[0].exercise = 'Cable raise';
  p.days[0].slots[1].sets = 1;
  const strict = (r) => { delete r.redundancy; r.volume.priority_tolerance = 0; };
  assert.match(failures(p, context(strict)), /Priority/);

  const warnings = [];
  const advisory = context((r) => { strict(r); r.volume.priority_enforcement = 'warn'; });
  assert.doesNotMatch(failures(p, advisory, warnings), /Priority/);
  assert.match(warnings.join('\n'), /Priority: shoulders/);
});

test('equipment_unavailable also matches exercise names', () => {
  const ctx = context((r) => { r.constraints.equipment_unavailable = ['row machine']; });
  assert.match(failures(plan(), ctx), /equipment_unavailable/);
});

test('without rest_ceiling_factor there is no rest ceiling', () => {
  const ctx = context((r) => { delete r.session.rest_ceiling_factor; });
  const p = plan();
  p.days[0].slots[0].rest_s = 900;
  assert.doesNotMatch(failures(p, ctx), /rests 900s/);
});
