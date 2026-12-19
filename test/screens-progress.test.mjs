/* All numbers below are fabricated. */
import { test, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import { state } from '../app/js/store.js';
import { render, weightPoints, actions } from '../app/js/screens-progress.js';
import rulesExample from '../supabase/seed/rules.example.json' with { type: 'json' };
import { isoWeekStart, ymd, addDays } from '../app/js/engine.js';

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

beforeEach(() => {
  reset();
  actions['progress-segment']({ dataset: { segment: 'lifts' } });
});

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
  assert.ok(html.indexOf('hero-load') < html.indexOf('<svg class="chart'), 'the latest figure sits above the chart');
});

test('progress opens on Lifts and the other segments are one tap away', () => {
  const html = render({});
  assert.match(html, /data-action="progress-segment" data-segment="lifts"[^>]*aria-pressed="true"/);
  assert.match(html, /data-segment="volume"/);
  assert.match(html, /data-segment="body"/);
  assert.match(html, /data-segment="calendar"/);
  assert.doesNotMatch(html, /class="bar-fill/);
  assert.doesNotMatch(html, /cal-grid/);
  const calendar = render({ segment: 'calendar' });
  assert.match(calendar, /cal-grid/);
  assert.ok(calendar.indexOf('hero-load') < calendar.indexOf('cal-grid'));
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
  const html = render({ segment: 'volume' });
  assert.match(html, /class="bar-fill/);
  assert.match(html, /short 4/, 'chest logged 6 against a minimum of 10');
});

test('the body weight trend is drawn with its rate', () => {
  const html = render({ segment: 'body' });
  assert.match(html, /70\.4/);
  assert.match(html, /0\.13/);
});

test('a table view of the volume numbers is available', () => {
  assert.match(render({ segment: 'volume' }), /<table/);
});

test('no lift history at all says so instead of drawing an empty chart', () => {
  reset({ liftHistory: {}, liftState: [{ exercise_id: 'ex-2', last_date: null, last_weight: null }] });
  const html = render({});
  assert.match(html, /nothing logged/i);
});

test('no body metrics says so', () => {
  reset({ bodyTrend: [] });
  assert.match(render({ segment: 'body' }), /no weigh-ins/i);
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
  const html = render({ segment: 'body' });
  assert.match(html, /data-action="body-unit" data-unit="kg"[^>]*aria-pressed="true"/);
  assert.match(html, /data-action="body-unit" data-unit="lb"[^>]*aria-pressed="false"/);
  assert.match(html, /chart-hover/);
  assert.match(html, /92\.2 kg/);
});

test('switching to lb converts every reading and the rate', () => {
  reset({ bodyMetrics: WEIGHINS });
  const html = render({ segment: 'body', bodyUnit: 'lb' });
  assert.match(html, /data-unit="lb"[^>]*aria-pressed="true"/);
  assert.match(html, /203\.\d lb/);
  assert.doesNotMatch(html, /92\.2 kg/);
  render({ segment: 'body', bodyUnit: 'kg' });
});

test('weightPoints keeps one reading per day, oldest first, converted', () => {
  const pts = weightPoints(WEIGHINS, [], 'kg');
  assert.deepEqual(pts.map((p) => p.date), ['2026-11-04', '2026-11-12']);
  assert.equal(pts[1].y, 45.36);
  assert.deepEqual(weightPoints([{ date: '2026-11-04', weight: null, unit: null }], [], 'kg'), []);
});

test('with no individual weigh-ins the weekly averages are charted', () => {
  reset({ bodyMetrics: [] });
  assert.match(render({ segment: 'body', bodyUnit: 'kg' }), /70\.4 kg/);
});

test('the time frame dropdown filters the readings and defaults to all time', () => {
  const today = ymd(new Date());
  reset({ bodyMetrics: [
    { date: today, weight: 91.0, unit: 'kg' },
    { date: addDays(today, -40), weight: 95.5, unit: 'kg' },
  ] });
  const all = render({ segment: 'body', bodyRange: 'all' });
  assert.match(all, /<option value="all" selected>/);
  assert.match(all, /95\.5 kg/);
  const month = render({ segment: 'body', bodyRange: '1m' });
  assert.match(month, /<option value="1m" selected>/);
  assert.doesNotMatch(month, /95\.5 kg/);
  for (const label of ['1 week', '1 month', '3 months', '6 months', '1 year']) assert.match(month, new RegExp(label));
  reset({ bodyMetrics: [{ date: addDays(today, -40), weight: 95.5, unit: 'kg' }] });
  assert.match(render({ segment: 'body', bodyRange: '1w' }), /No weigh-ins in the last 1 week/);
  render({ segment: 'body', bodyRange: 'all' });
});

test('the Trend button toggles a trend line over the chart', () => {
  const today = ymd(new Date());
  reset({ bodyMetrics: [
    { date: today, weight: 91.0, unit: 'kg' },
    { date: addDays(today, -10), weight: 90.0, unit: 'kg' },
  ] });
  assert.doesNotMatch(render({ segment: 'body', bodyTrend: false }), /class="trendline"/);
  const on = render({ segment: 'body', bodyTrend: true });
  assert.match(on, /class="trendline"/);
  assert.match(on, /data-action="body-trend"[^>]*aria-pressed="true"/);
  render({ segment: 'body', bodyTrend: false });
});

test('the Average button toggles the average line', () => {
  const today = ymd(new Date());
  reset({ bodyMetrics: [
    { date: today, weight: 91.0, unit: 'kg' },
    { date: addDays(today, -10), weight: 90.0, unit: 'kg' },
  ] });
  assert.doesNotMatch(render({ segment: 'body', bodyAverage: false }), /class="avgline"/);
  const on = render({ segment: 'body', bodyAverage: true });
  assert.match(on, /class="avgline"/);
  assert.match(on, /avg 90\.5 kg/);
  assert.match(on, /data-action="body-average"[^>]*aria-pressed="true"/);
  render({ segment: 'body', bodyAverage: false });
});
