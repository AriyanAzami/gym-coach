import { test } from 'node:test';
import assert from 'node:assert/strict';
import { DELOAD_MARKER, DELOAD_JOB_WINDOW_MS, deloadAsked, estimatedOneRepMax } from '../app/js/engine.js';

const now = Date.parse('2031-05-20T12:00:00Z');
const job = (over) => ({ instructions: `${DELOAD_MARKER} cut the sets`, status: 'done', created_at: '2031-05-18T09:00:00Z', ...over });

test('deload marker and job window are shared screen constants', () => {
  assert.equal(typeof DELOAD_MARKER, 'string');
  assert.ok(DELOAD_MARKER.length > 0);
  assert.equal(DELOAD_JOB_WINDOW_MS, 7 * 86400000);
});

test('deloadAsked sees a recent deload job', () => {
  assert.equal(deloadAsked({ jobs: [job()], now }), true);
});

test('deloadAsked ignores failed, old and unrelated jobs', () => {
  assert.equal(deloadAsked({ jobs: [job({ status: 'failed' })], now }), false);
  assert.equal(deloadAsked({ jobs: [job({ created_at: '2031-05-01T09:00:00Z' })], now }), false);
  assert.equal(deloadAsked({ jobs: [job({ instructions: 'Write a new block' })], now }), false);
  assert.equal(deloadAsked({ jobs: null, now }), false);
});

test('estimatedOneRepMax is Epley, a single is the load itself', () => {
  assert.equal(estimatedOneRepMax(60, 1), 60);
  assert.equal(estimatedOneRepMax(60, 6), 72);
  assert.equal(estimatedOneRepMax(41.5, 7), 51.2);
});

test('estimatedOneRepMax is null for non-positive or missing input', () => {
  assert.equal(estimatedOneRepMax(0, 5), null);
  assert.equal(estimatedOneRepMax(50, 0), null);
  assert.equal(estimatedOneRepMax(null, 5), null);
  assert.equal(estimatedOneRepMax(50, null), null);
  assert.equal(estimatedOneRepMax(50, NaN), null);
  assert.equal(estimatedOneRepMax(50, Infinity), null);
});
