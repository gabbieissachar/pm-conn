'use strict';

// Tests for the message box's @-mention rules (prototype/mention.js). Run from the repo root:
//   node --test setup/transcript-reader/mention.test.js
// The file runs in a bare sandbox: no page, no server, no registry. The names below are invented.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const m = vm.runInNewContext(fs.readFileSync(path.join(__dirname, 'prototype', 'mention.js'), 'utf8') + '\nreaderMention', {});

const listed = rows => Array.from(rows, r => r.name);
// find() also says the whole word; most tests only look at the three numbers and the letters before the caret.
const tok = t => t && { start: t.start, end: t.end, query: t.query };
const S = (name, live = false, harness = 'claude', pending = 0) => ({ name, harness, live, pending });
const SESSIONS = [
  S('co-op-research'), S('co-op-learning'), S('camper', true, 'conn'), S('corebrain-dev', true), S('extra-big-boss', true),
  S('teach-camper', true), S('wks-fleet-messaging-churn'), S('research'), S('Research-notes'),
];

test('an @word is found at the start of the box, after a space or a line break, and after an opening bracket or quote', () => {
  assert.deepEqual(tok(m.find('@cam', 4)), { start: 0, end: 4, query: 'cam' });
  assert.deepEqual(tok(m.find('ask @cam', 8)), { start: 4, end: 8, query: 'cam' });
  assert.deepEqual(tok(m.find('hello\n@cam', 10)), { start: 6, end: 10, query: 'cam' });
  assert.deepEqual(tok(m.find('hello\t@cam', 10)), { start: 6, end: 10, query: 'cam' });
  assert.deepEqual(tok(m.find('(@cam', 5)), { start: 1, end: 5, query: 'cam' });
  assert.deepEqual(tok(m.find('["@cam', 6)), { start: 2, end: 6, query: 'cam' });
  assert.deepEqual(tok(m.find("'@cam", 5)), { start: 1, end: 5, query: 'cam' });
});

test('the word is the whole name, also the letters after the caret, so a caret moving inside it keeps the same word', () => {
  assert.equal(m.find('@camper', 7).word, 'camper');
  assert.equal(m.find('@camper', 4).word, 'camper');
  assert.equal(m.find('@camper', 1).word, 'camper');
  assert.equal(m.find('ask @cam now', 8).word, 'cam');
  assert.equal(m.find('@camper-two.v2 next', 3).word, 'camper-two.v2');
  assert.equal(m.find('@', 1).word, '');
});

test('a bare @ opens the list with nothing typed yet', () => {
  assert.deepEqual(tok(m.find('@', 1)), { start: 0, end: 1, query: '' });
  assert.deepEqual(tok(m.find('tell @', 6)), { start: 5, end: 6, query: '' });
});

test('the letters of a name, dots, dashes, underscores and digits are all part of the word', () => {
  assert.equal(m.find('@co-op-research.v2_b3', 21).query, 'co-op-research.v2_b3');
});

test('an address, a command or a second @ never opens the list', () => {
  assert.equal(m.find('mail me at jordan@acmecorp.example', 34), null);
  assert.equal(m.find('git@github.com:org/repo', 10), null);
  assert.equal(m.find('@@cam', 5), null);
  assert.equal(m.find('a/@cam', 6), null);
  assert.equal(m.find('x@', 2), null);
});

test('only the part before the caret counts: the caret inside a word, before the @ or after a space finds nothing or the shorter word', () => {
  assert.deepEqual(tok(m.find('@camper', 4)), { start: 0, end: 4, query: 'cam' });
  assert.equal(m.find('@camper', 0), null);
  assert.deepEqual(tok(m.find('@camper', 1)), { start: 0, end: 1, query: '' });
  assert.equal(m.find('@camper now', 8), null, 'after the space the word is over');
  assert.equal(m.find('@camper, now', 8), null);
  assert.equal(m.find('plain words', 5), null);
  assert.equal(m.find('', 0), null);
});

test('a caret that is missing or out of range is taken as the end of the text, or the start', () => {
  assert.deepEqual(tok(m.find('hi @cam', undefined)), { start: 3, end: 7, query: 'cam' });
  assert.deepEqual(tok(m.find('hi @cam', 99)), { start: 3, end: 7, query: 'cam' });
  assert.equal(m.find('hi @cam', -5), null);
  assert.equal(m.find(null, 0), null);
});

test('a word longer than any registered name opens nothing', () => {
  const longest = '@' + 'a'.repeat(m.MAX_NAME);
  assert.equal(m.find(longest, longest.length).query.length, m.MAX_NAME);
  const tooLong = '@' + 'a'.repeat(m.MAX_NAME + 1);
  assert.equal(m.find(tooLong, tooLong.length), null);
});

test('nothing typed lists every session, live ones first, each group by name', () => {
  const names = listed(m.rank(SESSIONS, ''));
  assert.deepEqual(names, ['camper', 'corebrain-dev', 'extra-big-boss', 'teach-camper', 'co-op-learning', 'co-op-research', 'research', 'Research-notes', 'wks-fleet-messaging-churn']);
});

test('an exact name comes first, then names that start with it, then a word that starts with it, then names that contain it', () => {
  const names = listed(m.rank(SESSIONS, 'research'));
  assert.deepEqual(names, ['research', 'Research-notes', 'co-op-research']);
  const some = [S('abc-camp'), S('xcampx'), S('camp'), S('camper-two'), S('big-camper')];
  assert.deepEqual(listed(m.rank(some, 'camp')), ['camp', 'camper-two', 'abc-camp', 'big-camper', 'xcampx']);
});

test('inside one kind of match live sessions come first and the rest follow by name', () => {
  const some = [S('team-b'), S('team-a'), S('team-c', true), S('team-d', true)];
  assert.deepEqual(listed(m.rank(some, 'team')), ['team-c', 'team-d', 'team-a', 'team-b']);
});

test('case does not matter, and the name keeps its own case', () => {
  assert.deepEqual(listed(m.rank(SESSIONS, 'CAMPER')), ['camper', 'teach-camper']);
  assert.deepEqual(listed(m.rank(SESSIONS, 'research-N')), ['Research-notes']);
});

test('a name that does not match is not listed, and nothing matching gives an empty list', () => {
  assert.equal(m.rank(SESSIONS, 'zzz').length, 0);
  assert.equal(m.rank([], 'a').length, 0);
  assert.equal(m.rank(null, 'a').length, 0);
});

test('a row says which stretch of the name matched, and carries what the page shows', () => {
  const [row] = m.rank([S('co-op-research', false, 'claude', 2)], 'res');
  assert.deepEqual({ ...row }, { name: 'co-op-research', harness: 'claude', live: false, pending: 2, from: 6, to: 9 });
  const [all] = m.rank([S('camper', true, 'conn')], '');
  assert.deepEqual({ ...all }, { name: 'camper', harness: 'conn', live: true, pending: 0, from: 0, to: 0 });
});

test('a row without a usable name is skipped, and the input is left as it was', () => {
  const input = [S('good'), null, { name: '' }, { harness: 'claude' }, { name: 7 }, { name: 'also-good', live: 'yes', harness: 3, pending: -4 }];
  const before = JSON.stringify(input);
  const rows = m.rank(input, '');
  assert.deepEqual(listed(rows), ['also-good', 'good']);
  assert.deepEqual({ ...rows[0] }, { name: 'also-good', harness: '', live: false, pending: 0, from: 0, to: 0 }, 'a live that is not true is not live');
  assert.equal(JSON.stringify(input), before);
});

test('a very long registry is cut to the most that is useful to scroll', () => {
  const many = Array.from({ length: m.MAX_ROWS + 50 }, (_, i) => S('session-' + String(i).padStart(4, '0')));
  assert.equal(m.rank(many, '').length, m.MAX_ROWS);
  assert.equal(m.rank(many, 'session-0000')[0].name, 'session-0000');
});

test('a pick replaces the @word with @name and a space', () => {
  const t = m.find('ask @cam', 8);
  const r = m.insert('ask @cam', t, 'camper');
  assert.deepEqual({ ...r }, { text: 'ask @camper ', caret: 12, inserted: '@camper ' });
});

test('a pick in the middle keeps the words after the caret, and adds no second space', () => {
  const text = 'ask @cam about it';
  const t = m.find(text, 8);
  assert.deepEqual({ ...m.insert(text, t, 'camper') }, { text: 'ask @camper about it', caret: 11, inserted: '@camper' });
  const tight = 'ask @camabout';
  const t2 = m.find(tight, 8);
  assert.equal(m.insert(tight, t2, 'camper').text, 'ask @camper about', 'a word that touches the caret is kept, after a space');
  const line = 'ask @cam\nnext';
  assert.equal(m.insert(line, m.find(line, 8), 'camper').text, 'ask @camper\nnext');
});

test('a pick with nothing typed after the @ gives the whole name', () => {
  const t = m.find('@', 1);
  assert.deepEqual({ ...m.insert('@', t, 'corebrain-dev') }, { text: '@corebrain-dev ', caret: 15, inserted: '@corebrain-dev ' });
});

test('the keys: Down, Up, Enter, Tab and Esc work the list, and Enter or Tab pick', () => {
  const open = { open: true, rows: 3 };
  const key = (k, extra = {}) => m.keyAction(open, { key: k, ...extra });
  assert.equal(key('ArrowDown'), 'next');
  assert.equal(key('ArrowUp'), 'prev');
  assert.equal(key('Enter'), 'pick');
  assert.equal(key('Tab'), 'pick');
  assert.equal(key('Escape'), 'close');
  assert.equal(key('n', { ctrlKey: true }), 'next');
  assert.equal(key('p', { ctrlKey: true }), 'prev');
  assert.equal(key('a'), null, 'a letter goes to the box and narrows the list');
  assert.equal(key('ArrowLeft'), null, 'the caret moves; the page then looks at the word again');
  assert.equal(key('Backspace'), null);
});

test('Shift+Enter, Cmd+Enter, Ctrl+Enter and Alt keys keep their own meaning in the box', () => {
  const open = { open: true, rows: 3 };
  for (const extra of [{ shiftKey: true }, { metaKey: true }, { ctrlKey: true }, { altKey: true }]) {
    assert.equal(m.keyAction(open, { key: 'Enter', ...extra }), null, JSON.stringify(extra));
  }
  assert.equal(m.keyAction(open, { key: 'ArrowDown', shiftKey: true }), null);
  assert.equal(m.keyAction(open, { key: 'ArrowDown', metaKey: true }), null);
  assert.equal(m.keyAction(open, { key: 'Tab', shiftKey: true }), null);
});

test('while an input method is composing, no key belongs to the list', () => {
  for (const k of ['Enter', 'ArrowDown', 'Escape', 'Tab']) assert.equal(m.keyAction({ open: true, rows: 3 }, { key: k, isComposing: true }), null, k);
  for (const k of ['Enter', 'ArrowDown', 'Escape', 'Tab']) assert.equal(m.keyAction({ open: true, rows: 3 }, { key: k, keyCode: 229 }), null, 'Safari reports the end of a composition as key 229: ' + k);
});

test('a closed list answers no key, and a list with no row answers only Esc, so Enter still sends', () => {
  assert.equal(m.keyAction({ open: false, rows: 3 }, { key: 'Enter' }), null);
  assert.equal(m.keyAction({ open: false, rows: 3 }, { key: 'Escape' }), null);
  const empty = { open: true, rows: 0 };
  assert.equal(m.keyAction(empty, { key: 'Enter' }), null);
  assert.equal(m.keyAction(empty, { key: 'Tab' }), null);
  assert.equal(m.keyAction(empty, { key: 'ArrowDown' }), null);
  assert.equal(m.keyAction(empty, { key: 'Escape' }), 'close');
  assert.equal(m.keyAction(null, { key: 'Enter' }), null);
});

test('the highlight goes round at both ends and stays inside the list', () => {
  assert.equal(m.move(0, 3, 'next'), 1);
  assert.equal(m.move(2, 3, 'next'), 0);
  assert.equal(m.move(0, 3, 'prev'), 2);
  assert.equal(m.move(2, 3, 'prev'), 1);
  assert.equal(m.move(5, 3, 'stay'), 2);
  assert.equal(m.move(-1, 3, 'stay'), 0);
  assert.equal(m.move(0, 0, 'next'), -1);
  assert.equal(m.move(0, 1, 'next'), 0);
});

test('what the empty list says: loading, unreadable, nobody registered, or no match', () => {
  assert.equal(m.emptyText({ loading: true, available: true, total: 0, query: '' }), 'Loading registered sessions…');
  assert.equal(m.emptyText({ loading: false, available: false, reason: 'fm-session is not installed here.', total: 0, query: 'a' }), 'fm-session is not installed here.');
  assert.equal(m.emptyText({ loading: false, available: false, total: 0, query: 'a' }), 'The registered sessions could not be read.');
  assert.equal(m.emptyText({ loading: false, available: true, total: 0, query: '' }), 'No session is registered. A session registers with fm-session register.');
  assert.equal(m.emptyText({ loading: false, available: true, total: 9, query: 'zzz' }), 'No registered session matches @zzz.');
});

test('the empty list says when fm-session is slow, and when newer names are being read behind it', () => {
  assert.equal(m.emptyText({ loading: true, slow: true, available: true, total: 0, query: 'demo' }), 'Still reading the registered sessions, fm-session is slow right now…');
  assert.equal(m.emptyText({ loading: false, slow: true, reading: true, available: true, total: 9, query: 'zzz' }), 'No registered session matches @zzz. Looking for newer ones…', 'a list the page has, newer one coming');
  assert.equal(m.emptyText({ loading: false, reading: true, available: true, total: 0, query: '' }), 'No session is registered. A session registers with fm-session register. Looking for newer ones…');
  assert.equal(m.emptyText({ loading: false, reading: false, available: true, total: 9, query: 'zzz' }), 'No registered session matches @zzz.', 'nothing reading: nothing said of it');
  assert.equal(m.emptyText({ loading: false, reading: true, available: false, reason: 'fm-session could not list the registered sessions.', total: 0, query: 'a' }), 'fm-session could not list the registered sessions.');
});

test('a long name is found by how it starts, a word of it, letters inside a word, and by capitals: "the @demo" finds the demo session among 41', () => {
  const name = 'demo-2026-11-19-demo-my-garden-paper-hidden-casting';
  const many = [S(name, true)];
  for (let n = 1; n <= 40; n++) many.push(S('lab-session-' + String(n).padStart(2, '0'), n % 3 === 0));
  const typed = 'the @demo';
  const token = m.find(typed, typed.length);
  assert.deepEqual(tok(token), { start: 4, end: 9, query: 'demo' });
  assert.deepEqual(listed(m.rank(many, token.query)), [name], 'starts with it');
  for (const q of ['hidden', 'garden', 'paper', 'asting', 'DEMO', 'my-gar', '2026-11-19', name]) assert.deepEqual(listed(m.rank(many, q)), [name], q);
  assert.deepEqual({ ...m.rank(many, 'demo')[0] }, { name, harness: 'claude', live: true, pending: 0, from: 0, to: 4 }, 'the first four letters are the marked ones');
  assert.equal(m.rank(many, 'garden')[0].from, 'demo-2026-11-19-demo-my-'.length, 'a word in the middle is marked where it is');
});

test('a screen reader hears the name, the harness and whether it is live', () => {
  assert.equal(m.describe({ name: 'camper', harness: 'conn', live: true }), 'camper, conn, live');
  assert.equal(m.describe({ name: 'co-op-research', harness: '', live: false }), 'co-op-research, session, not live');
});

test('the page gets the rules from this file alone: it names no page object, and a walk of typing, picking and sending ends with plain @name text', () => {
  // The walk the page does: type, find, rank, pick, insert; the message that goes is plain text.
  let text = 'ask ', caret = 4;
  text += '@'; caret += 1;
  assert.equal(m.rank(SESSIONS, m.find(text, caret).query).length, SESSIONS.length);
  text += 'teach'; caret += 5;
  const token = m.find(text, caret);
  const rows = m.rank(SESSIONS, token.query);
  assert.deepEqual(listed(rows), ['teach-camper']);
  const done = m.insert(text, token, rows[0].name);
  assert.equal(done.text.trim(), 'ask @teach-camper');
  assert.equal(m.find(done.text, done.caret), null, 'after a pick the list stays shut');
});
