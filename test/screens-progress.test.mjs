/* All numbers below are fabricated. */
import { test, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import { state } from '../app/js/store.js';
import { render, weightPoints, exposures, actions } from '../app/js/screens-progress.js';
import rulesExample from '../supabase/seed/rules.example.json' with { type: 'json' };
import { isoWeekStart, ymd, addDays, estimatedOneRepMax, toUnit } from '../app/js/engine.js';

// The volume card shows the current week, so the fixture has to be this week.
const THIS_WEEK = isoWeekStart(ymd(new Date()));

const EXERCISES = [
  { id: 'ex-1', name: 'Bench press', primary_muscle: 'chest', secondary_muscles: ['arms'], equipment: 'barbell', load_mode: 'total', active: true },
  { id: 'ex-2', name: 'Dumbbell curl', primary_muscle: 'arms', secondary_muscles: [], equipment: 'dumbbell', load_mode: 'per_hand', active: true },
];

const HISTORY = [
  { session_id: 's1', date: '2026-09-07', exercise_id: 'ex-1', set_no: 1, weight: 175, unit: 'lb', reps: 8, partial: false },
  { session_id: 's1', date: '2026-09-07', exercise_id: 'ex-1', set_no: 2, weight: 175, unit: 'lb', reps: 7, partial: false },
  { session_id: 's2', date: '2026-10-05', exercise_id: 'ex-1', set_no: 1, weight: 185, unit: 'lb', reps: 8, partial: false },
  { session_id: 's3', date: '2026-10-30', exercise_id: 'ex-1', set_no: 1, weight: 190, unit: 'lb', reps: 5, partial: false },
];

function reset(over = {}) {
  Object.assign(state, {
    user: { id: 'u-1' },
    loaded: true,
    online: true,
    pendingWrites: 0,
    rules: structuredClone(rulesExample),
    exercises: EXERCISES,
    liftState: [
      { exercise_id: 'ex-1', last_date: '2026-10-30', last_weight: 190, last_unit: 'lb' },
      { exercise_id: 'ex-2', last_date: null, last_weight: null, last_unit: null },
    ],
    liftHistory: { 'ex-1': HISTORY },
    weeklyVolume: [
      { week_start: THIS_WEEK, muscle: 'chest', total_sets: 6, direct_sets: 6, indirect_sets: 0 },
      { week_start: THIS_WEEK, muscle: 'back', total_sets: 10, direct_sets: 10, indirect_sets: 0 },
    ],
    bodyTrend: [
      { week_start: '2026-11-02', avg_weight: 70.4, unit: 'kg', entries: 1, rate_3w: 0.13 },
      { week_start: '2026-10-12', avg_weight: 70.0, unit: 'kg', entries: 1, rate_3w: null },
    ],
    trainingRate: { per_week_4w: 3 },
    ...over,
  });
}

beforeEach(() => reset());

test('an exercise picker lists the lifts with history', () => {
  const html = render({});
  assert.match(html, /<select[^>]*data-action="pick-lift"/);
  assert.match(html, /Bench press/);
});

test('the picker does not offer a lift that has never been logged', () => {
  assert.doesNotMatch(render({}), /<option[^>]*>Dumbbell curl/);
});

test('the lift chart is drawn for the picked exercise', () => {
  const html = render({ exerciseId: 'ex-1' });
  assert.match(html, /<svg/);
  assert.match(html, /175 lb/, 'the first point is labelled');
  assert.match(html, /190 lb/, 'the last point is labelled');
});

test('one point per session, not one per set', () => {
  const html = render({ exerciseId: 'ex-1' });
  // Scope to the lift figure: the body-weight chart further down has dots too.
  const figure = html.match(/<figure class="chart-fig">[\s\S]*?<\/figure>/)[0];
  assert.match(figure, /Bench press/, 'the first figure should be the lift chart');
  assert.equal([...figure.matchAll(/class="dot"/g)].length, 3, 'two sets on one day are one exposure');
});

test('an empty lift range only shows older sessions after Show all', () => {
  const old = { ...HISTORY[0], date: addDays(ymd(new Date()), -90) };
  reset({ liftHistory: { 'ex-1': [old] } });
  const html = render({ exerciseId: 'ex-1', range: '8w' });
  assert.match(html, /No sessions in this range/);
  assert.match(html, /data-action="pick-range" data-range="all">Show all/);
  assert.doesNotMatch(html, /175 lb|Session history/);
  actions['pick-range']({ dataset: { range: 'all' } });
  assert.match(render(), /175 lb/);
});

test('weekly volume is drawn as bars against the minimum', () => {
  const html = render({});
  assert.match(html, /class="bar-fill/);
  assert.match(html, /short 4/, 'chest logged 6 against a minimum of 10');
});

test('the body weight trend is drawn with its rate', () => {
  const html = render({});
  assert.match(html, /70\.4/);
  assert.match(html, /0\.13/);
});

test('a table view of the volume numbers is available', () => {
  assert.match(render({}), /<table/);
});

test('no lift history at all says so instead of drawing an empty chart', () => {
  reset({ liftHistory: {}, liftState: [{ exercise_id: 'ex-2', last_date: null, last_weight: null }] });
  const html = render({});
  assert.match(html, /nothing logged/i);
});

test('no body metrics says so', () => {
  reset({ bodyTrend: [] });
  assert.match(render({}), /no weigh-ins/i);
});

test('a hostile exercise name cannot inject markup', () => {
  const nasty = structuredClone(EXERCISES);
  nasty[0].name = '<img src=x onerror=alert(1)>';
  reset({ exercises: nasty });
  const html = render({ exerciseId: 'ex-1' });
  assert.doesNotMatch(html, /<img src=x/);
  assert.match(html, /&lt;img src=x/);
});

test('rendering never throws on an empty database', () => {
  reset({
    rules: null, exercises: [], liftState: [], liftHistory: {},
    weeklyVolume: [], bodyTrend: [], trainingRate: null,
  });
  assert.doesNotThrow(() => render({}));
});

// ---- body weight card ----

const WEIGHINS = [
  { date: '2026-11-04', weight: 92.2, unit: 'kg', notes: null },
  { date: '2026-11-12', weight: 100, unit: 'lb', notes: null },
  { date: '2026-11-12', weight: 50, unit: 'kg', notes: 'older duplicate day' },
];

test('the body weight card shows kg by default with a kg/lb switch', () => {
  reset({ bodyMetrics: WEIGHINS });
  const html = render({});
  assert.match(html, /data-action="body-unit" data-unit="kg"[^>]*aria-pressed="true"/);
  assert.match(html, /data-action="body-unit" data-unit="lb"[^>]*aria-pressed="false"/);
  assert.match(html, /chart-hover/);
  assert.match(html, /92\.2 kg/);
});

test('switching to lb converts every reading and the rate', () => {
  reset({ bodyMetrics: WEIGHINS });
  const html = render({ bodyUnit: 'lb' });
  assert.match(html, /data-unit="lb"[^>]*aria-pressed="true"/);
  assert.match(html, /203\.\d lb/);
  assert.doesNotMatch(html, /92\.2 kg/);
  render({ bodyUnit: 'kg' });
});

test('weightPoints keeps one reading per day, oldest first, converted', () => {
  const pts = weightPoints(WEIGHINS, [], 'kg');
  assert.deepEqual(pts.map((p) => p.date), ['2026-11-04', '2026-11-12']);
  assert.equal(pts[1].y, 45.36);
  assert.deepEqual(weightPoints([{ date: '2026-11-04', weight: null, unit: null }], [], 'kg'), []);
});

test('with no individual weigh-ins the weekly averages are charted', () => {
  reset({ bodyMetrics: [] });
  assert.match(render({ bodyUnit: 'kg' }), /70\.4 kg/);
});

test('the time frame dropdown filters the readings and defaults to all time', () => {
  const today = ymd(new Date());
  reset({ bodyMetrics: [
    { date: today, weight: 91.0, unit: 'kg' },
    { date: addDays(today, -40), weight: 95.5, unit: 'kg' },
  ] });
  const all = render({ bodyRange: 'all' });
  assert.match(all, /<option value="all" selected>/);
  assert.match(all, /95\.5 kg/);
  const month = render({ bodyRange: '1m' });
  assert.match(month, /<option value="1m" selected>/);
  assert.doesNotMatch(month, /95\.5 kg/);
  for (const label of ['1 week', '1 month', '3 months', '6 months', '1 year']) assert.match(month, new RegExp(label));
  reset({ bodyMetrics: [{ date: addDays(today, -40), weight: 95.5, unit: 'kg' }] });
  assert.match(render({ bodyRange: '1w' }), /No weigh-ins in the last 1 week/);
  render({ bodyRange: 'all' });
});

test('the Trend button toggles a trend line over the chart', () => {
  const today = ymd(new Date());
  reset({ bodyMetrics: [
    { date: today, weight: 91.0, unit: 'kg' },
    { date: addDays(today, -10), weight: 90.0, unit: 'kg' },
  ] });
  assert.doesNotMatch(render({ bodyTrend: false }), /class="trendline"/);
  const on = render({ bodyTrend: true });
  assert.match(on, /class="trendline"/);
  assert.match(on, /data-action="body-trend"[^>]*aria-pressed="true"/);
  render({ bodyTrend: false });
});

test('the Average button toggles the average line', () => {
  const today = ymd(new Date());
  reset({ bodyMetrics: [
    { date: today, weight: 91.0, unit: 'kg' },
    { date: addDays(today, -10), weight: 90.0, unit: 'kg' },
  ] });
  assert.doesNotMatch(render({ bodyAverage: false }), /class="avgline"/);
  const on = render({ bodyAverage: true });
  assert.match(on, /class="avgline"/);
  assert.match(on, /avg 90\.5 kg/);
  assert.match(on, /data-action="body-average"[^>]*aria-pressed="true"/);
  render({ bodyAverage: false });
});

// ---- estimated one-rep max ----

test('the lift card switches to estimated 1RM and shows the engine value', () => {
  const rows = [
    { session_id: 'm1', date: '2026-09-10', exercise_id: 'ex-1', set_no: 1, weight: 160, unit: 'lb', reps: 6, partial: false },
    { session_id: 'm2', date: '2026-10-10', exercise_id: 'ex-1', set_no: 1, weight: 180, unit: 'lb', reps: 5, partial: false },
  ];
  reset({ liftHistory: { 'ex-1': rows } });

  const loadHtml = render({ exerciseId: 'ex-1', range: 'all', liftMetric: 'load' });
  assert.match(loadHtml, /data-action="pick-lift-metric" data-metric="load"[^>]*aria-pressed="true"/);
  assert.match(loadHtml, /data-action="pick-lift-metric" data-metric="e1rm"[^>]*aria-pressed="false"/);
  assert.match(loadHtml, /160 lb/);
  assert.doesNotMatch(loadHtml, /Estimated 1RM/);

  actions['pick-lift-metric']({ dataset: { metric: 'e1rm' } });
  const e1rmHtml = render({ exerciseId: 'ex-1' });
  assert.match(e1rmHtml, /data-action="pick-lift-metric" data-metric="e1rm"[^>]*aria-pressed="true"/);
  assert.match(e1rmHtml, /Bench press — Estimated 1RM/);
  assert.match(e1rmHtml, /Estimated one-rep max/);
  assert.equal(estimatedOneRepMax(160, 6), 192);
  assert.equal(estimatedOneRepMax(180, 5), 210);
  assert.match(e1rmHtml, /192 lb/);
  assert.match(e1rmHtml, /210 lb/);
  assert.match(e1rmHtml, /\+18 lb/);
  assert.match(e1rmHtml, /<th class="n">Est\. 1RM<\/th>/);
  render({ liftMetric: 'load' });
});

test('per-session estimated 1RM picks the best full set, falls back to partials, and matches the lift unit', () => {
  const rows = [
    // Lighter weight with more reps yields the higher full-set estimate (220 vs 210).
    { session_id: 'p1', date: '2026-09-01', exercise_id: 'ex-1', set_no: 1, weight: 180, unit: 'lb', reps: 5, partial: false },
    { session_id: 'p1', date: '2026-09-01', exercise_id: 'ex-1', set_no: 2, weight: 165, unit: 'lb', reps: 10, partial: false },
    // A higher partial set (266) is ignored when a full set (210) exists.
    { session_id: 'p2', date: '2026-09-15', exercise_id: 'ex-1', set_no: 1, weight: 210, unit: 'lb', reps: 8, partial: true },
    { session_id: 'p2', date: '2026-09-15', exercise_id: 'ex-1', set_no: 2, weight: 175, unit: 'lb', reps: 6, partial: false },
    // When every set is partial, fall back to the highest partial (200 vs 180).
    { session_id: 'p3', date: '2026-10-01', exercise_id: 'ex-1', set_no: 1, weight: 150, unit: 'lb', reps: 6, partial: true },
    { session_id: 'p3', date: '2026-10-01', exercise_id: 'ex-1', set_no: 2, weight: 150, unit: 'lb', reps: 10, partial: true },
  ];
  const pts = exposures(rows, 'lb');
  assert.deepEqual(pts.map((p) => p.e1rm), [220, 210, 200]);

  // Mixed units convert into the latest session's unit via toUnit.
  const mixed = [
    { session_id: 'u1', date: '2026-09-01', exercise_id: 'ex-1', set_no: 1, weight: 100, unit: 'kg', reps: 6, partial: false },
    { session_id: 'u2', date: '2026-10-01', exercise_id: 'ex-1', set_no: 1, weight: 225, unit: 'lb', reps: 5, partial: false },
  ];
  const mixedPts = exposures(mixed, 'kg');
  assert.equal(mixedPts[0].e1rmUnit, 'lb');
  assert.equal(mixedPts[0].e1rm, estimatedOneRepMax(toUnit(100, 'kg', 'lb'), 6));
  assert.equal(mixedPts[1].e1rm, 262.5);

  reset({ liftHistory: { 'ex-1': mixed } });
  const html = render({ exerciseId: 'ex-1', range: 'all', liftMetric: 'e1rm' });
  assert.match(html, /264\.6 lb/);
  assert.match(html, /262\.5 lb/);
  render({ liftMetric: 'load' });
});

test('the estimated 1RM chart respects the selected range', () => {
  const today = ymd(new Date());
  const rows = [
    { session_id: 'r1', date: addDays(today, -90), exercise_id: 'ex-1', set_no: 1, weight: 150, unit: 'lb', reps: 6, partial: false },
    { session_id: 'r2', date: addDays(today, -20), exercise_id: 'ex-1', set_no: 1, weight: 180, unit: 'lb', reps: 5, partial: false },
    { session_id: 'r3', date: addDays(today, -5), exercise_id: 'ex-1', set_no: 1, weight: 200, unit: 'lb', reps: 6, partial: false },
  ];
  reset({ liftHistory: { 'ex-1': rows } });

  const shortHtml = render({ exerciseId: 'ex-1', range: '8w', liftMetric: 'e1rm' });
  const shortFig = shortHtml.match(/<figure class="chart-fig">[\s\S]*?<\/figure>/)[0];
  assert.equal([...shortFig.matchAll(/class="dot"/g)].length, 2);
  assert.match(shortFig, /210 lb/);
  assert.match(shortFig, /240 lb/);
  assert.doesNotMatch(shortHtml, /180 lb/);
  assert.match(shortHtml, /\+30 lb/);

  const allHtml = render({ exerciseId: 'ex-1', range: 'all', liftMetric: 'e1rm' });
  const allFig = allHtml.match(/<figure class="chart-fig">[\s\S]*?<\/figure>/)[0];
  assert.equal([...allFig.matchAll(/class="dot"/g)].length, 3);
  assert.match(allFig, /180 lb/);
  assert.match(allFig, /240 lb/);
  assert.match(allHtml, /\+60 lb/);
  render({ range: 'all', liftMetric: 'load' });
});

test('lifts with no usable load or reps show no broken 1RM chart and no NaN or null', () => {
  const bwExercise = { id: 'ex-bw', name: 'Pull-up', primary_muscle: 'back', secondary_muscles: ['arms'], equipment: 'bodyweight', load_mode: 'total', active: true };
  const cases = [
    [{ session_id: 'bw1', date: '2026-10-01', exercise_id: 'ex-bw', set_no: 1, weight: null, unit: null, reps: 12, partial: false }],
    [{ session_id: 'bw2', date: '2026-10-01', exercise_id: 'ex-bw', set_no: 1, weight: 0, unit: 'lb', reps: 10, partial: false }],
    [{ session_id: 'bw3', date: '2026-10-01', exercise_id: 'ex-bw', set_no: 1, weight: 140, unit: 'lb', reps: null, partial: false }],
  ];
  for (const rows of cases) {
    assert.equal(exposures(rows, 'lb')[0].e1rm, null);
    reset({
      exercises: [bwExercise],
      liftState: [{ exercise_id: 'ex-bw', last_date: '2026-10-01', last_weight: rows[0].weight, last_unit: rows[0].unit }],
      liftHistory: { 'ex-bw': rows },
    });
    const html = render({ exerciseId: 'ex-bw', range: 'all', liftMetric: 'e1rm' });
    assert.doesNotMatch(html, /data-action="pick-lift-metric"/);
    assert.doesNotMatch(html, /Estimated 1RM/);
    assert.doesNotMatch(html, /Nothing logged yet/);
    assert.doesNotMatch(html, /\bNaN\b|\bnull\b/);
  }
  render({ exerciseId: 'ex-1', range: 'all', liftMetric: 'load' });
});

test('a hostile exercise name is escaped in the estimated 1RM view', () => {
  const nasty = structuredClone(EXERCISES);
  nasty[0].name = '<img src=x onerror=alert(1)>';
  reset({ exercises: nasty });
  const html = render({ exerciseId: 'ex-1', range: 'all', liftMetric: 'e1rm' });
  assert.doesNotMatch(html, /<img src=x/);
  assert.match(html, /&lt;img src=x/);
  render({ exerciseId: 'ex-1', range: 'all', liftMetric: 'load' });
});
