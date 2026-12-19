/* Shell navigation: five tabs, Journal inside Coach, gear to Health and Settings. */
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { gearSheet } from '../app/js/ui.js';
import { render as renderToday } from '../app/js/screens-today.js';
import { state } from '../app/js/store.js';

const html = readFileSync('app/index.html', 'utf8');
const app = readFileSync('app/js/app.js', 'utf8');

test('the tab bar is Today, Log, Block, Progress and Coach', () => {
  const tabs = [...html.matchAll(/class="tab"[^>]*data-tab="([^"]+)"/g)].map((m) => m[1]);
  assert.deepEqual(tabs, ['today', 'workout', 'block', 'progress', 'coach']);
  assert.doesNotMatch(html, /data-tab="journal"/);
  assert.doesNotMatch(html, /data-tab="health"/);
  assert.doesNotMatch(html, /data-tab="settings"/);
});

test('the gear opens Health and Settings', () => {
  const sheet = gearSheet();
  assert.match(sheet, /data-action="go-tab" data-tab="health"/);
  assert.match(sheet, /data-action="go-tab" data-tab="settings"/);
  assert.match(app, /open-gear/);
  assert.match(app, /gearSheet/);
});

test('Today carries the gear, with a dot when Health needs attention', () => {
  state.healthRuns = [];
  assert.match(renderToday(), /data-action="open-gear"/);
  assert.doesNotMatch(renderToday(), /gear-dot/);
  state.healthRuns = [{ status: 'failed', created_at: '2026-12-01T00:00:00Z', findings: [], error: 'stopped' }];
  assert.match(renderToday(), /class="gear-dot bad"/);
  state.healthRuns = [];
});
