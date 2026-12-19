/* All numbers below are fabricated. */
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { bodyStatus } from '../app/js/engine.js';

const rules = { nutrition: { protein_g_per_kg: 2, gain_band_kg_per_week: [0.1, 0.3] } };
const week = (week_start, avg_weight, rate_3w, entries = 3) => ({ week_start, avg_weight, unit: 'kg', entries, rate_3w });

test('no weigh-ins means no status rather than an invented one', () => {
  assert.equal(bodyStatus({ bodyTrend: [], rules }), null);
});

test('a flat trend is below a gain band and the protein target follows the latest weight', () => {
  const s = bodyStatus({ bodyTrend: [week('2026-01-05', 70, null), week('2026-01-26', 70.5, 0.02)], rules });
  assert.equal(s.latest_kg, 70.5);
  assert.equal(s.rate_kg_per_week, 0.02);
  assert.equal(s.verdict, 'below_band');
  assert.equal(s.protein_g_per_day, 141);
  assert.deepEqual(s.band_kg_per_week, [0.1, 0.3]);
});

test('a rate inside or above the band is labelled so', () => {
  assert.equal(bodyStatus({ bodyTrend: [week('2026-01-26', 70, 0.2)], rules }).verdict, 'in_band');
  assert.equal(bodyStatus({ bodyTrend: [week('2026-01-26', 70, 0.5)], rules }).verdict, 'above_band');
});

test('the latest week with a rate decides, even if a newer week has none yet', () => {
  const s = bodyStatus({ bodyTrend: [week('2026-01-26', 71, 0.25), week('2026-02-02', 71.2, null, 1)], rules });
  assert.equal(s.latest_kg, 71.2);
  assert.equal(s.rate_kg_per_week, 0.25);
  assert.equal(s.rate_week_start, '2026-01-26');
});

test('without a rate there is a weight but no verdict', () => {
  const s = bodyStatus({ bodyTrend: [week('2026-01-26', 70, null)], rules });
  assert.equal(s.verdict, 'not_enough_data');
});

test('a rate from before the latest two weeks is too old to give a verdict', () => {
  const s = bodyStatus({ bodyTrend: [week('2026-01-05', 70, 0.3), week('2026-02-02', 72, null)], rules });
  assert.equal(s.verdict, 'stale_rate');
  assert.equal(s.latest_kg, 72);
});

test('a rate from the week before the latest still counts', () => {
  const s = bodyStatus({ bodyTrend: [week('2026-01-26', 70, 0.2), week('2026-02-02', 70.2, null)], rules });
  assert.equal(s.verdict, 'in_band');
});
