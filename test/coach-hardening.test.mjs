import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { missingOutput } from '../coach/save.mjs';

const coach = readFileSync('.github/workflows/coach.yml', 'utf8').replace(/\r/g, '');
const KINDS = ['block', 'revise_block', 'checkin', 'ask', 'journal'];

test('plan jobs always run on Opus at high effort or above', () => {
  assert.match(coach, /const plan = k === 'block' \|\| k === 'revise_block'/);
  assert.match(coach, /!plan && c\.job && c\.job\.model === 'sonnet'/);
  assert.match(coach, /plan && \(asked === 'low' \|\| asked === 'medium'\) \? 'high'/);
});

test('a run that wrote nothing is retried once, and only once', () => {
  assert.equal((coach.match(/run_coach$/gm) ?? []).length, 1, 'one bare retry call');
  assert.match(coach, /if \[ ! -s "\$OUT" \]; then/);
  assert.match(coach, /run_coach \|\| echo/);
});

test('the retry appends to the log so the classifier sees both attempts', () => {
  assert.match(coach, />> work\/claude\.log 2>&1/);
  assert.doesNotMatch(coach, /[^>]> work\/claude\.log 2>&1/);
});

test('a missing output file is reported with a classified reason, never log text', () => {
  const secret = 'Authorization failed: invalid api key sk-test-fabricated';
  const msg = missingOutput('work/output.md', secret);
  assert.equal(msg, 'work/output.md was not written (claude authentication failed)');
  assert.doesNotMatch(msg, /sk-test/);
  assert.equal(missingOutput('work/output.md', ''), 'work/output.md was not written (the coach wrote nothing)');
  assert.equal(missingOutput('work/output.md', 'something odd'), 'work/output.md was not written (unclassified)');
});

for (const kind of KINDS) {
  test(`${kind}: the prompt makes the model a coach, not a yes-man`, () => {
    const text = readFileSync(`coach/prompts/${kind}.md`, 'utf8');
    assert.match(text, /head coach/i);
    assert.match(text, /you asked\s+for\s+it/i, 'it must forbid "because you asked"');
    assert.doesNotMatch(text, /may not substitute your own judgement/i);
    assert.doesNotMatch(text, /Honour it/);
  });
}

test('block and revise prompts require the redundancy tag and the Evidence label', () => {
  for (const kind of ['block', 'revise_block']) {
    const text = readFileSync(`coach/prompts/${kind}.md`, 'utf8');
    assert.match(text, /pattern:/);
    assert.match(text, /justification/);
    assert.match(text, /\*\*Evidence\*\*/);
  }
});
