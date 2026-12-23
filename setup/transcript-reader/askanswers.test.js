'use strict';

// node --test setup/transcript-reader/askanswers.test.js
// What a person may answer to each kind of dialog, and what the hook is told (askanswers.js). Pure: no file, socket or process.

const test = require('node:test');
const assert = require('node:assert/strict');
const { kindOf, questionsOf, decide, AnswerError, MAX_TEXT } = require('./askanswers');

const QUESTIONS = { questions: [
  { question: 'Which place?', header: 'Place', multiSelect: false, options: [{ label: 'Hill', description: 'up' }, { label: 'Lake', description: 'down' }] },
  { question: 'Which foods?', header: 'Food', multiSelect: true, options: [{ label: 'Rice' }, { label: 'Bread, white' }, { label: 'Fish' }] },
] };
const question = () => ({ kind: 'question', tool: 'AskUserQuestion', input: QUESTIONS });
const plan = () => ({ kind: 'plan', tool: 'ExitPlanMode', input: { plan: '## Steps\n1. Write it.', planFilePath: '/tmp/plan.md' } });
const bash = () => ({ kind: 'permission', tool: 'Bash', input: { command: 'ls' } });
const refused = (record, body, words) => assert.throws(() => decide(record, body), (error) => error instanceof AnswerError && (!words || words.test(error.message)), JSON.stringify(body));

test('the kind of a dialog is its tool: a question, a plan, or a permission prompt', () => {
  assert.equal(kindOf('AskUserQuestion'), 'question');
  assert.equal(kindOf('ExitPlanMode'), 'plan');
  for (const tool of ['Bash', 'Write', 'mcp__a__b', '', 'constructor', '__proto__', 'toString']) assert.equal(kindOf(tool), 'permission', tool);
});

test('a permission prompt is allowed or denied, and nothing else ever goes back with it', () => {
  assert.deepEqual(decide(bash(), { decision: 'allow' }), { state: 'allowed', hook: { decision: 'allow' } });
  const denied = decide(bash(), { decision: 'deny' });
  assert.equal(denied.state, 'denied');
  assert.deepEqual(Object.keys(denied.hook).sort(), ['decision', 'interrupt', 'message']);
  assert.equal(denied.hook.interrupt, true);
  assert.equal(decide(bash(), { decision: 'deny' }, { denyInterrupts: false }).hook.interrupt, false);
  for (const body of [{ decision: 'answer' }, { decision: 'approve' }, { decision: 'always' }, {}, { decision: 'allow', answers: [] }, { decision: 'allow', note: 'x' }, { decision: 'deny', note: 'x' }]) refused(bash(), body);
});

test('a question or a plan cannot be allowed: a bare allow answers neither', () => {
  refused(question(), { decision: 'allow' }, /answered, or not answered/);
  refused(question(), { decision: 'approve' });
  refused(plan(), { decision: 'allow' }, /approved, or kept/);
  refused(plan(), { decision: 'answer', answers: [] });
});

test('answers go back as the ask\'s own input with the chosen words added, keyed by the question', () => {
  const out = decide(question(), { decision: 'answer', answers: [{ picks: [1] }, { picks: [2, 0], other: '  and tea  ' }] });
  assert.equal(out.state, 'answered');
  assert.deepEqual(out.answers, ['Lake', 'Rice, Fish, and tea'], 'options in their own order, the typed words last');
  assert.deepEqual(out.hook, { decision: 'allow', updatedInput: { ...QUESTIONS, answers: { 'Which place?': 'Lake', 'Which foods?': 'Rice, Fish, and tea' } } });
  assert.equal('answers' in QUESTIONS, false, 'the ask is not changed');
});

test('a typed answer stands for a question by itself, and a label with a comma stays one label', () => {
  const out = decide(question(), { decision: 'answer', answers: [{ other: 'The river' }, { picks: [1] }] });
  assert.deepEqual(out.answers, ['The river', 'Bread, white']);
});

test('answers that do not fit the question are refused', () => {
  const ok = { picks: [0] };
  for (const [answers, words] of [
    [undefined, /every question/], [[ok], /every question/], [[ok, ok, ok], /every question/], [[{}, ok], /every question/], [[{ picks: [] }, ok], /every question/], [[{ other: '   ' }, ok], /every question/],
    [[{ picks: [0, 1] }, ok], /one answer/], [[{ picks: [0], other: 'x' }, ok], /one answer/],
    [[{ picks: [2] }, ok], /options shown/], [[{ picks: [-1] }, ok], /options shown/], [[{ picks: ['0'] }, ok], /options shown/], [[ok, { picks: [0, 0] }], /options shown/], [[{ picks: 0 }, ok], /options shown/],
    [[{ other: 'a\nb' }, ok], /one line/], [[{ other: 'a\u001b[31m' }, ok], /one line/], [[{ other: 'x'.repeat(MAX_TEXT + 1) }, ok], /at most/],
    [[{ other: 7 }, ok], /cannot be read/], [[{ picks: [0], label: 'Sea' }, ok], /cannot be read/], [[null, ok], /cannot be read/], [[[0], ok], /cannot be read/],
  ]) refused(question(), { decision: 'answer', answers }, words);
});

test('not answering a question stops the turn, as Esc does', () => {
  const out = decide(question(), { decision: 'deny' });
  assert.equal(out.state, 'denied');
  assert.equal(out.hook.decision, 'deny');
  assert.equal(out.hook.interrupt, true);
  assert.equal(out.hook.updatedInput, undefined);
});

test('approving a plan echoes it back and has the session ask before each edit', () => {
  const record = plan();
  assert.deepEqual(decide(record, { decision: 'approve' }), { state: 'approved', hook: { decision: 'allow', updatedInput: record.input, mode: 'default' } });
  refused(record, { decision: 'approve', note: 'x' });
});

test('keeping a plan in planning: a note is read and planned again, none stops the turn', () => {
  const noted = decide(plan(), { decision: 'deny', note: '  Add a test.\nThen stop. ' });
  assert.deepEqual(noted.hook, { decision: 'deny', message: 'Add a test.\nThen stop.', interrupt: false });
  assert.equal(noted.note, 'Add a test.\nThen stop.');
  assert.equal(decide(plan(), { decision: 'deny' }).hook.interrupt, true);
  assert.equal(decide(plan(), { decision: 'deny', note: '   ' }).hook.interrupt, true);
  refused(plan(), { decision: 'deny', note: 'x'.repeat(MAX_TEXT + 1) });
  refused(plan(), { decision: 'deny', note: 'a\u0007' });
  refused(plan(), { decision: 'deny', note: 5 });
});

test('a question a card could not answer whole is left to the pane', () => {
  const option = [{ label: 'A' }];
  for (const input of [
    null, {}, { questions: [] }, { questions: 'x' }, { questions: [{ question: '', options: option }] }, { questions: [{ question: 'Q?', options: [] }] },
    { questions: [{ question: 'Q?', options: option }, { question: 'Q?', options: option }] }, { questions: [{ question: 'Q?', options: [{ label: 'A' }, { label: 'A' }] }] },
    { questions: [{ question: 'Q?', options: [{ description: 'no label' }] }] }, { questions: Array.from({ length: 11 }, (_, i) => ({ question: 'Q' + i, options: option })) },
  ]) assert.equal(questionsOf(input), null, JSON.stringify(input));
  refused({ kind: 'question', input: {} }, { decision: 'answer', answers: [] }, /in the pane/);
});

test('a question worded like a prototype name is a key like any other', () => {
  const input = { questions: [{ question: '__proto__', options: [{ label: 'A' }] }] };
  const out = decide({ kind: 'question', input }, { decision: 'answer', answers: [{ picks: [0] }] });
  assert.equal(JSON.parse(JSON.stringify(out.hook.updatedInput)).answers.__proto__, 'A');
  assert.ok(Object.hasOwn(out.hook.updatedInput.answers, '__proto__'));
});
