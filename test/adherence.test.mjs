/* Every row and number below is fabricated. */
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { buildAdherence, buildContext } from '../coach/context.mjs';

const rules = JSON.parse(readFileSync('supabase/seed/rules.example.json', 'utf8'));
rules.priority = ['back', 'chest'];
rules.volume.indirect_factor = 0;

const data = (over = {}) => ({
  documents: [{ key: 'rules', version: 1, body_json: rules }, { key: 'manual', version: 1, body_md: 'm' }],
  exercises: [
    { id: 'e1', name: 'Row', primary_muscle: 'back', secondary_muscles: [] },
    { id: 'e2', name: 'Press', primary_muscle: 'chest', secondary_muscles: [] },
  ],
  sessions: [], sets: [], sessionExercises: [], liftState: [], trainingRate: { per_week_4w: 2 },
  bodyTrend: [], decisions: [], journal: [],
  notes: [{ id: 'n1', body: 'note', consumed_by_job: null, created_at: '2026-11-01T00:00:00Z' }],
  blocks: [{ id: 'b1', name: 'Block', status: 'active' }],
  days: [{ id: 'd1', block_id: 'b1', day_index: 0, name: 'A' }, { id: 'd2', block_id: 'b1', day_index: 1, name: 'B' }],
  slots: [
    { id: 's1', day_id: 'd1', position: 0, exercise_id: 'e1', sets: 4 },
    { id: 's2', day_id: 'd2', position: 0, exercise_id: 'e2', sets: 6 },
  ],
  weeklyVolume: [
    { week_start: '2026-11-02', muscle: 'back', total_sets: '3.00' },
    { week_start: '2026-11-09', muscle: 'back', total_sets: '5.00' },
    { week_start: '2026-11-16', muscle: 'chest', total_sets: '6.00' },
    { week_start: '2026-11-23', muscle: 'back', total_sets: '9.00' },
  ],
  ...over,
});

test('planned sets are judged at the observed rate and compared with logged sets', () => {
  const a = buildAdherence(data(), rules, '2026-11-30T00:00:00Z');
  const back = a.muscles.find((m) => m.muscle === 'back');
  assert.equal(a.weeks_counted, 4);
  assert.equal(back.planned_weekly_sets, 4);
  assert.equal(back.executed_weekly_sets, 4.25);
  assert.equal(a.muscles.find((m) => m.muscle === 'chest').executed_weekly_sets, 1.5);
});

test('the week still in progress is left out', () => {
  const a = buildAdherence(data(), rules, '2026-11-25T00:00:00Z');
  assert.equal(a.weeks_counted, 3);
  assert.equal(a.muscles.find((m) => m.muscle === 'back').executed_weekly_sets, 2.67);
});

test('no active block means no adherence', () => {
  assert.equal(buildAdherence(data({ blocks: [] }), rules, null), null);
});

test('no logged weeks reports zero weeks rather than inventing numbers', () => {
  assert.deepEqual(buildAdherence(data({ weeklyVolume: [] }), rules, null), { weeks_counted: 0, weeks_on_break: 0, muscles: [] });
});

test('only plan jobs use up the owner notes', () => {
  for (const [kind, spent] of [['block', true], ['revise_block', true], ['checkin', false], ['ask', false]]) {
    const ctx = buildContext(data(), { id: 'j', kind, instructions: null, created_at: '2026-11-30T00:00:00Z' });
    assert.deepEqual(ctx.consumed_note_ids, spent ? ['n1'] : [], kind);
    assert.deepEqual(ctx.coach_notes.map((n) => n.body), ['note'], `${kind} still reads them`);
  }
});

test('a week with nothing logged counts as zero instead of vanishing', () => {
  const weeklyVolume = [
    { week_start: '2026-11-02', muscle: 'back', total_sets: '4.00' },
    { week_start: '2026-11-09', muscle: 'back', total_sets: '4.00' },
    { week_start: '2026-11-23', muscle: 'back', total_sets: '4.00' },
  ];
  const a = buildAdherence(data({ weeklyVolume }), rules, '2026-11-30T00:00:00Z');
  assert.equal(a.weeks_counted, 4);
  assert.equal(a.muscles.find((m) => m.muscle === 'back').executed_weekly_sets, 3);
});

test('weeks before the first logged week are not counted as missed', () => {
  const weeklyVolume = [{ week_start: '2026-11-23', muscle: 'back', total_sets: '4.00' }];
  const a = buildAdherence(data({ weeklyVolume }), rules, '2026-11-30T00:00:00Z');
  assert.equal(a.weeks_counted, 1);
});

test('a complete week inside a no-training window is left out, not counted as zero', () => {
  const weeklyVolume = [
    { week_start: '2026-11-02', muscle: 'back', total_sets: '4.00' },
    { week_start: '2026-11-09', muscle: 'back', total_sets: '4.00' },
    { week_start: '2026-11-23', muscle: 'back', total_sets: '4.00' },
  ];
  const availability = [{ starts_on: '2026-11-16', ends_on: '2026-11-22', sessions_per_week: null }];
  const a = buildAdherence(data({ weeklyVolume, availability }), rules, '2026-11-30T00:00:00Z');
  assert.equal(a.weeks_counted, 3);
  assert.equal(a.weeks_on_break, 1);
  assert.equal(a.muscles.find((m) => m.muscle === 'back').executed_weekly_sets, 4);
});
