/* All numbers below are fabricated. */
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { plannedGroupCoverage } from '../app/js/engine.js';

const coverage = {
  groups: {
    legs: { muscles: ['quads', 'hamstrings'], min_weekly_sets: 6, min_weekly_frequency: 1 },
    pull: { muscles: ['back'], min_weekly_sets: 4, min_weekly_frequency: 1 },
  },
};

const exercises = [
  { id: 'squat', primary_muscle: 'quads', secondary_muscles: ['hamstrings'] },
  { id: 'curl', primary_muscle: 'hamstrings', secondary_muscles: [] },
  { id: 'row', primary_muscle: 'back', secondary_muscles: ['arms'] },
  { id: 'press', primary_muscle: 'chest', secondary_muscles: [] },
];

const days = [
  { id: 'a', day_index: 0 },
  { id: 'b', day_index: 1 },
  { id: 'c', day_index: 2 },
];

const find = (rows, group) => rows.find((r) => r.group === group);

test('no coverage rules means nothing to report', () => {
  assert.deepEqual(plannedGroupCoverage({ days, slots: [], exercises, rules: {}, perWeekRate: 2 }), []);
});

test('an all-upper plan reports the leg group as missing entirely', () => {
  const slots = [
    { day_id: 'a', exercise_id: 'row', sets: 4 },
    { day_id: 'b', exercise_id: 'press', sets: 4 },
    { day_id: 'c', exercise_id: 'row', sets: 4 },
  ];
  const legs = find(plannedGroupCoverage({ days, slots, exercises, rules: { coverage }, perWeekRate: 3 }), 'legs');
  assert.equal(legs.sets, 0);
  assert.equal(legs.frequency, 0);
  assert.equal(legs.shortBySets, 6);
  assert.equal(legs.shortByFrequency, 1);
});

test('direct sets only: secondary work does not cover a group', () => {
  const slots = [{ day_id: 'a', exercise_id: 'row', sets: 10 }];
  const rules = { coverage: { groups: { arms: { muscles: ['arms'], min_weekly_sets: 2, min_weekly_frequency: 1 } } } };
  const arms = find(plannedGroupCoverage({ days, slots, exercises, rules, perWeekRate: 3 }), 'arms');
  assert.equal(arms.sets, 0);
});

test('one leg day in a three-day rotation at a low rate is below once a week', () => {
  const slots = [
    { day_id: 'a', exercise_id: 'row', sets: 4 },
    { day_id: 'b', exercise_id: 'squat', sets: 4 },
    { day_id: 'b', exercise_id: 'curl', sets: 4 },
    { day_id: 'c', exercise_id: 'row', sets: 4 },
  ];
  // 8 leg sets per 3-day cycle, 1.5 sessions a week: 8 * 1.5 / 3 = 4 sets, 1 * 1.5 / 3 = 0.5 a week
  const legs = find(plannedGroupCoverage({ days, slots, exercises, rules: { coverage }, perWeekRate: 1.5 }), 'legs');
  assert.equal(legs.sets, 4);
  assert.equal(legs.frequency, 0.5);
  assert.equal(legs.shortBySets, 2);
  assert.equal(legs.shortByFrequency, 0.5);
});

test('legs on every day of a full-body rotation meet both floors', () => {
  const slots = days.flatMap((d) => [
    { day_id: d.id, exercise_id: 'squat', sets: 3 },
    { day_id: d.id, exercise_id: 'row', sets: 2 },
  ]);
  const rows = plannedGroupCoverage({ days, slots, exercises, rules: { coverage }, perWeekRate: 2 });
  assert.equal(find(rows, 'legs').frequency, 2);
  assert.equal(find(rows, 'legs').shortBySets, 0);
  assert.equal(find(rows, 'legs').shortByFrequency, 0);
});

test('with no observed rate one full cycle a week is assumed', () => {
  const slots = [{ day_id: 'b', exercise_id: 'squat', sets: 3 }];
  const legs = find(plannedGroupCoverage({ days, slots, exercises, rules: { coverage }, perWeekRate: null }), 'legs');
  assert.equal(legs.sets, 3);
  assert.equal(legs.frequency, 1);
});

test('a draft slot that carries its exercise inline is counted', () => {
  const slots = [{ day_id: 'a', exercise_id: null, sets: 6, exercise: { primary_muscle: 'quads', secondary_muscles: [] } }];
  const legs = find(plannedGroupCoverage({ days: [days[0]], slots, exercises, rules: { coverage }, perWeekRate: 1 }), 'legs');
  assert.equal(legs.sets, 6);
  assert.equal(legs.frequency, 1);
});
