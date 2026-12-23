'use strict';

// Tests for the app's own lines on a Craft Anything turn (prototype/applines.js). Run from the repo root:
//   node --test setup/transcript-reader/applines.test.js
// The file runs in a bare sandbox: its functions take a turn and say what the page draws. Every line is synthetic.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const view = vm.runInNewContext(fs.readFileSync(path.join(__dirname, 'prototype', 'applines.js'), 'utf8') + '\nappLines', { Set, Array, Number, String });
const plain = (value) => JSON.parse(JSON.stringify(value));
const line = (at, k, t) => ({ at, k, t });
const turn = (...lines) => ({ uid: 'u1', app: lines });

test('a turn with no lines says nothing, whatever an older copy left in its place', () => {
  for (const ex of [{ uid: 'x' }, { uid: 'x', app: [] }, { uid: 'x', app: null }, { uid: 'x', app: 'text' }, null, undefined]) {
    const s = view.summary(ex);
    assert.equal(s.total, 0);
    assert.equal(s.latest, null);
    assert.equal(s.text, '');
    assert.equal(s.attention, '');
    assert.deepEqual(plain(view.rows(ex)), []);
  }
});

test('the row says how many lines and what the newest is', () => {
  const s = view.summary(turn(line(100, 'stage', 'Building the first version…'), line(200, 'check', 'Ready: all 2 checks pass.')));
  assert.equal(s.total, 2);
  assert.deepEqual(plain(s.latest), { at: 200, k: 'check', t: 'Ready: all 2 checks pass.' });
  assert.equal(s.text, '2 lines from the app · Ready: all 2 checks pass.');
  assert.equal(view.summary(turn(line(1, 'stage', 'One'))).text, '1 line from the app · One');
  assert.equal(s.attention, '');
});

test('a failed check or an error is "bad", a question is "ask", and a failure wins over a question', () => {
  assert.equal(view.summary(turn(line(1, 'stage', 'a'), line(2, 'fail', 'Round 1 · build · failed'))).attention, 'bad');
  assert.equal(view.summary(turn(line(1, 'error', 'The app could not save'))).attention, 'bad');
  assert.equal(view.summary(turn(line(1, 'ask', 'Waiting for your answer: colour?'))).attention, 'ask');
  assert.equal(view.summary(turn(line(1, 'ask', 'q'), line(2, 'fail', 'f'))).attention, 'bad');
  assert.equal(view.summary(turn(line(1, 'fail', 'f'), line(2, 'check', 'Round 2 · build · passed'))).attention, 'bad', 'what the app said, not what is true now');
});

test('the rows are the lines in order, each with its mark and its words', () => {
  const rows = plain(view.rows(turn(
    line(1, 'stage', 'Getting the builder ready…'), line(2, 'check', 'Round 1 · build · passed'), line(3, 'fail', 'Round 2 · own-tests · failed'),
    line(4, 'ask', 'Waiting for your answer: which?'), line(5, 'preview', 'Try it at http://localhost:5173/'), line(6, 'error', 'It broke'), line(7, 'note', 'The builder\'s turn ended'))));
  assert.deepEqual(rows.map(r => [r.k, r.mark, r.words, r.attention]), [
    ['stage', '·', 'Stage', ''], ['check', '✓', 'Check', ''], ['fail', '✗', 'Check failed', 'bad'], ['ask', '?', 'Waiting for you', 'ask'],
    ['preview', '↗', 'Address to try it at', ''], ['error', '!', 'Error', 'bad'], ['note', '·', 'Note', ''],
  ]);
  assert.deepEqual(rows.map(r => r.at), [1, 2, 3, 4, 5, 6, 7]);
  assert.equal(rows[4].t, 'Try it at http://localhost:5173/');
});

test('a kind the page does not know is drawn as a note, and a line without words or a time is left out', () => {
  const ex = turn(line(1, 'something new', 'kept'), line(2, 'stage', ''), line('late', 'stage', 'no time'), { at: 3, k: 'stage' }, null, line(4, 'stage', 'ok'));
  assert.deepEqual(plain(view.rows(ex)).map(r => [r.k, r.t]), [['note', 'kept'], ['stage', 'ok']]);
  assert.equal(view.summary(ex).total, 2);
});

test('the words are text only: markup in a line is never read as markup by these functions', () => {
  const rows = view.rows(turn(line(1, 'stage', '<img src=x onerror=alert(1)>')));
  assert.equal(rows[0].t, '<img src=x onerror=alert(1)>');
  assert.equal(typeof rows[0].t, 'string');
});
