/* All numbers below are fabricated. */
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { checkinDue } from '../app/js/engine.js';

const RULES = { checkin: { reminder_days: 14 } };
const BLOCK = { id: 'bl-1', status: 'active', starts_on: '2026-03-01', created_at: '2026-02-28T20:00:00Z' };
const job = (over) => ({ id: 'j', kind: 'checkin', status: 'done', created_at: '2026-03-02T08:00:00Z', finished_at: '2026-03-02T08:10:00Z', ...over });

test('due once the interval has passed since the last finished check-in', () => {
  const due = checkinDue({ jobs: [job({})], activeBlock: BLOCK, rules: RULES, today: '2026-03-16' });
  assert.deepEqual(due, { since: '2026-03-02', days: 14, every: 14 });
});

test('not due a day before the interval', () => {
  assert.equal(checkinDue({ jobs: [job({})], activeBlock: BLOCK, rules: RULES, today: '2026-03-15' }), null);
});

test('with no check-in yet, counts from the start of the active block', () => {
  const due = checkinDue({ jobs: [], activeBlock: BLOCK, rules: RULES, today: '2026-03-20' });
  assert.equal(due.since, '2026-03-01');
  assert.equal(due.days, 19);
});

test('a block started after the last check-in resets the clock', () => {
  const block = { ...BLOCK, starts_on: '2026-03-10' };
  assert.equal(checkinDue({ jobs: [job({})], activeBlock: block, rules: RULES, today: '2026-03-20' }), null);
});

test('a block with no start date counts from when it was created', () => {
  const block = { ...BLOCK, starts_on: null };
  const due = checkinDue({ jobs: [], activeBlock: block, rules: RULES, today: '2026-03-14' });
  assert.equal(due.since, '2026-02-28');
});

test('failed check-ins do not reset the clock', () => {
  const jobs = [job({}), job({ id: 'k', status: 'failed', created_at: '2026-03-15T08:00:00Z', finished_at: '2026-03-15T08:01:00Z' })];
  assert.ok(checkinDue({ jobs, activeBlock: BLOCK, rules: RULES, today: '2026-03-16' }));
});

test('a check-in already queued or running hides the reminder', () => {
  for (const status of ['queued', 'running']) {
    const jobs = [job({}), job({ id: 'q', status, finished_at: null, created_at: '2026-03-20T08:00:00Z' })];
    assert.equal(checkinDue({ jobs, activeBlock: BLOCK, rules: RULES, today: '2026-03-20' }), null);
  }
});

test('other job kinds do not count as a check-in', () => {
  const jobs = [job({ kind: 'ask', created_at: '2026-03-15T08:00:00Z', finished_at: '2026-03-15T08:05:00Z' })];
  assert.ok(checkinDue({ jobs, activeBlock: BLOCK, rules: RULES, today: '2026-03-16' }));
});

test('no reminder without the rules setting, a date, or anything to count from', () => {
  assert.equal(checkinDue({ jobs: [], activeBlock: BLOCK, rules: {}, today: '2026-09-01' }), null);
  assert.equal(checkinDue({ jobs: [], activeBlock: BLOCK, rules: RULES, today: null }), null);
  assert.equal(checkinDue({ jobs: [], activeBlock: null, rules: RULES, today: '2026-09-01' }), null);
});
