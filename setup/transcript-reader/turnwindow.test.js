'use strict';

// Tests for the turns the lite page draws on a phone (prototype/turnwindow.js, and the places in prototype/template.html that use it). Run from the repo root:
//   node --test setup/transcript-reader/turnwindow.test.js
// The module runs in a bare sandbox (pure functions and one small store). The page's side is read from template.html as text, as layout.test.js and lite.test.js read the page;
// the page in a real browser is e2e/phone-lite-check.js (sections G, H and I).

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const turnWindow = vm.runInNewContext(fs.readFileSync(path.join(__dirname, 'prototype', 'turnwindow.js'), 'utf8') + '\nturnWindow', { Math, Number, String, Map, Array });
const template = fs.readFileSync(path.join(__dirname, 'prototype', 'template.html'), 'utf8');
const range = (w, sid, length) => ({ ...w.range(sid, length) });

test('the number of turns comes from the page\'s tag, or from ?turns=, and anything else is all of them', () => {
  assert.equal(turnWindow.limit('150', ''), 150);
  assert.equal(turnWindow.limit('', ''), 0, 'an empty tag (the laptop\'s page) draws every turn');
  assert.equal(turnWindow.limit(null, ''), 0, 'no tag at all (the hosted copy)');
  assert.equal(turnWindow.limit('150', '?turns=40'), 40, 'the address overrides the tag');
  assert.equal(turnWindow.limit('150', '?conn=2&turns=40&watch=1'), 40);
  assert.equal(turnWindow.limit('150', '?turns=0'), 0, '0 draws every turn on a phone, too');
  assert.equal(turnWindow.limit('', '?turns=60'), 60, 'and sets a number where the server set none');
  for (const bad of ['abc', '-5', '1.5', '1e3', ' 150', '150 ', '0x10']) assert.equal(turnWindow.limit(bad, ''), 0, JSON.stringify(bad));
  for (const bad of ['?turns=abc', '?turns=-1', '?turns=', '?xturns=5', '?turns=123456']) assert.equal(turnWindow.limit('150', bad), 150, 'a bad address leaves the tag: ' + bad);
  assert.equal(turnWindow.limit('99999', ''), 5000, 'five digits at most, and never more than 5000');
  assert.equal(turnWindow.limit('123456', ''), 0, 'six digits is not a number here');
  assert.equal(turnWindow.limit('5000', ''), 5000);
  assert.equal(turnWindow.MAX, 5000);
});

test('with no number the page draws every turn, whatever it is asked', () => {
  const w = turnWindow.create(0);
  assert.equal(w.active, false);
  assert.deepEqual(range(w, 'a', 5000), { from: 0, to: 5000 });
  w.more('a', 5000); w.later('a', 5000);
  assert.equal(w.latest('a', 5000), false);
  assert.equal(w.reveal('a', 5000, 7), false);
  assert.deepEqual(range(w, 'a', 5000), { from: 0, to: 5000 });
});

test('a conversation that fits is drawn whole; a longer one draws its newest turns', () => {
  const w = turnWindow.create(150);
  assert.equal(w.active, true);
  assert.deepEqual(range(w, 'short', 150), { from: 0, to: 150 });
  assert.deepEqual(range(w, 'short', 40), { from: 0, to: 40 });
  assert.deepEqual(range(w, 'long', 151), { from: 1, to: 151 });
  assert.deepEqual(range(w, 'long', 2120), { from: 1970, to: 2120 });
  assert.deepEqual(range(w, 'long', 2120), { from: 1970, to: 2120 }, 'asking again changes nothing');
});

test('Show earlier draws the next step of turns above, never past the first one', () => {
  const w = turnWindow.create(150);
  assert.equal(range(w, 'c', 400).from, 250);
  w.more('c', 400);
  assert.equal(range(w, 'c', 400).from, 100);
  w.more('c', 400);
  assert.deepEqual(range(w, 'c', 400), { from: 0, to: 400 }, 'the last 100 are fewer than a step: all of them are drawn');
  w.more('c', 400);
  assert.equal(range(w, 'c', 400).from, 0);
  const steps = turnWindow.create(150, 50);
  assert.equal(range(steps, 'c', 400).from, 250);
  steps.more('c', 400);
  assert.equal(range(steps, 'c', 400).from, 200, 'a step of its own');
  w.more('short', 100);
  assert.deepEqual(range(w, 'short', 100), { from: 0, to: 100 }, 'a conversation that fits has nothing earlier');
});

test('a turn that something goes to is drawn: down to the newest turn when that is not far, else in a window of its own', () => {
  const w = turnWindow.create(150);  // most: 600
  assert.deepEqual(range(w, 'c', 2120), { from: 1970, to: 2120 });
  assert.equal(w.reveal('c', 2120, 2000), false, 'a turn already drawn changes nothing');
  assert.equal(w.reveal('c', 2120, 1970), false);
  assert.equal(w.reveal('c', 2120, 1800), true);
  assert.deepEqual(range(w, 'c', 2120), { from: 1792, to: 2120 }, 'turn 1800 and the 8 before it, still down to the newest turn');
  assert.equal(w.reveal('c', 2120, 1800), false, 'once');
  assert.equal(w.reveal('c', 2120, 1700), true);
  assert.deepEqual(range(w, 'c', 2120), { from: 1692, to: 2120 });
  assert.equal(w.reveal('c', 2120, 1000), true, 'more than 600 turns away from the newest: a window around the turn');
  assert.deepEqual(range(w, 'c', 2120), { from: 992, to: 1142 }, 'turn 1000 and the 8 before it, and 150 turns in all');
  assert.equal(w.reveal('c', 2120, 1100), false, 'a turn inside the window');
  assert.equal(w.reveal('c', 2120, 1141), false);
  for (const bad of [-1, 2120, 3000, 1.5, NaN, '5', undefined, null]) assert.equal(w.reveal('c', 2120, bad), false, String(bad));
  assert.equal(turnWindow.create(150).reveal('short', 100, 5), false, 'a conversation that fits has everything drawn');
  const next = turnWindow.create(150);
  next.range('d', 2000);
  assert.equal(next.reveal('d', 2000, 3, 0), true);
  assert.deepEqual(range(next, 'd', 2000), { from: 3, to: 153 }, 'a window starts at the turn when nothing comes before it');
  assert.equal(next.reveal('d', 2000, 1, 8), true);
  assert.deepEqual(range(next, 'd', 2000), { from: 0, to: 153 }, 'never before the first turn (the window keeps its last turn)');
});

test('a detached window moves by its own rules: earlier, later, a turn outside it, and back to the newest', () => {
  const w = turnWindow.create(150);
  w.range('c', 2120);
  w.reveal('c', 2120, 1000);
  assert.deepEqual(range(w, 'c', 2120), { from: 992, to: 1142 });
  w.more('c', 2120);
  assert.deepEqual(range(w, 'c', 2120), { from: 842, to: 1142 }, 'earlier turns come in above');
  w.later('c', 2120);
  assert.deepEqual(range(w, 'c', 2120), { from: 842, to: 1292 }, 'later turns come in below');
  assert.equal(w.reveal('c', 2120, 700), true, 'a turn before it');
  assert.deepEqual(range(w, 'c', 2120), { from: 692, to: 1292 }, 'draws down to it, at most 600 turns in all');
  assert.equal(w.reveal('c', 2120, 500), true);
  assert.deepEqual(range(w, 'c', 2120), { from: 492, to: 1092 }, 'and gives up the latest ones when that is more than 600');
  assert.equal(w.reveal('c', 2120, 1800), true, 'a turn after it');
  assert.deepEqual(range(w, 'c', 2120), { from: 1792, to: 1942 }, 'a window of its own around it');
  w.later('c', 2120); w.later('c', 2120);
  assert.deepEqual(range(w, 'c', 2120), { from: 1792, to: 2120 }, 'asking for later turns until the end attaches the window to the newest turn again');
  assert.equal(w.latest('c', 2120), false, 'an attached window is not moved by "latest"');
  w.reveal('c', 2120, 100);
  assert.equal(w.latest('c', 2120), true, 'a detached one is, as a conversation opens');
  assert.deepEqual(range(w, 'c', 2120), { from: 1970, to: 2120 }, 'the newest 150 again');
  assert.equal(w.latest('c', 2120), false);
});

test('a conversation that grows: an attached window slides until the reader asked for more, then keeps its first turn; a detached one stays put', () => {
  const w = turnWindow.create(150);
  assert.equal(range(w, 'c', 400).from, 250);
  assert.equal(range(w, 'c', 401).from, 251, 'a new turn pushes the oldest drawn one off the top, so a page left open stays the same size');
  assert.equal(range(w, 'c', 410).from, 260);
  w.more('c', 410);
  assert.equal(range(w, 'c', 410).from, 110);
  assert.equal(range(w, 'c', 412).from, 110, 'after Show earlier the first turn stays and the window grows: what was scrolled up to does not move');
  assert.deepEqual(range(w, 'c', 420), { from: 110, to: 420 });
  const other = turnWindow.create(150);
  other.range('c', 2000);
  other.reveal('c', 2000, 1800);
  assert.equal(range(other, 'c', 2000).from, 1792);
  assert.equal(range(other, 'c', 2003).from, 1792, 'a turn drawn by a link or a pin behaves the same');
  const far = turnWindow.create(150);
  far.range('c', 2000);
  far.reveal('c', 2000, 1000);
  assert.deepEqual(range(far, 'c', 2000), { from: 992, to: 1142 });
  assert.deepEqual(range(far, 'c', 2050), { from: 992, to: 1142 }, 'new turns arrive at the end, which this window does not draw');
});

test('each conversation has its own window, and a shorter one is drawn whole', () => {
  const w = turnWindow.create(150);
  assert.equal(range(w, 'a', 1000).from, 850);
  w.more('a', 1000);
  assert.equal(range(w, 'b', 1000).from, 850);
  assert.equal(range(w, 'a', 1000).from, 700);
  assert.deepEqual(range(w, 'a', 100), { from: 0, to: 100 }, 'a conversation that became shorter than the limit');
  assert.equal(range(w, 'a', 1000).from, 700, 'and the one the reader asked for more of keeps what they asked for if it comes back');
});

// ---------------------------------------------------------------- the page's side (template.html, read as text)

const between = (from, to) => { const a = template.indexOf(from); assert.ok(a >= 0, from); const b = template.indexOf(to, a); assert.ok(b > a, to); return template.slice(a, b); };

test('the page makes one window from the tag, on the lite page only', () => {
  assert.match(template, /<meta name="reader-turns" content="">/, 'the built file carries the tag empty: the server fills it in for a phone');
  assert.match(template, /const windowed = turnWindow\.create\(MODE === "live" \? turnWindow\.limit\(turnsTag && turnsTag\.content, location\.search\) : 0\);/);
  assert.match(template, /^\/\*__TURNWINDOW__\*\/$/m);
});

test('the turns are drawn from the window\'s first turn to its last, with a row at each end, by their own numbers', () => {
  const draw = between('const range = windowed.range(sid, exs.length);', 'turnsDrawn = {');
  assert.match(draw, /const startAt = Math\.max\(range\.from, session\.partial \? session\.partial\.from : 0\), endAt = range\.to;/, 'a conversation held as its newest turns never draws a hollow one');
  assert.match(draw, /drawnFrom = startAt; drawnTo = endAt;/);
  assert.match(draw, /if \(startAt > 0\) main\.append\(earlierRow\(session, startAt\)\);/);
  assert.match(draw, /exs\.forEach\(\(ex, i\) => \{\s*if \(i < startAt \|\| i >= endAt\) return;/, 'the loop keeps the turn\'s own number i, so every id and key is what it was');
  assert.match(draw, /exchangeNode\(state\.showWakes \? \{ \.\.\.ex, folded: false \} : ex, i, sid\)/);
  assert.match(draw, /if \(endAt < exs\.length\) main\.append\(laterRow\(session, endAt\)\);\s*main\.append\(\.\.\.pendingNodes\(session\)\);/, 'the row below the turns, and the notes about what is being sent after it');
});

test('everything that goes to a turn draws it first: a link, a pin, a search match, the way back from a document, and the previous and next message of yours', () => {
  const goTo = between('function goTo(si, index, part, opts, found) {', '// ---------------------------------------------------------------- the task menu');
  assert.match(goTo, /if \(state\.view === "reader" && state\.session === si\) \{ if \(revealTurn\(si, index\)\) render\(\); show\(\); return; \}/);
  assert.match(goTo, /whenReady\(\(\) => \{ revealTurn\(si, index\); render\(\); show\(\); \}\)/);
  assert.match(template, /state\.view = "reader"; setAddress\(\); revealTurn\(state\.session, index\); render\(\);/);
  const jump = between('function jump(kind, dir) {', '// ---------------------------------------------------------------- going to a turn');
  assert.match(jump, /if \(!target && dir < 0 && drawnFrom > 0\) \{/);
  assert.match(jump, /windowed\.reveal\(session\.id, session\.exchanges\.length, earlier\.i, 4\)/);
  assert.match(jump, /if \(dir > 0 && drawnTo < session\.exchanges\.length && \(!target \|\| atBottom\(\)\)\) \{/);
  assert.match(jump, /windowed\.reveal\(session\.id, session\.exchanges\.length, later\.i, 4\)/);
  // The callers that reach a turn do it through goTo: pins, the reply queue, a message link, a search match.
  const callers = template.match(/\bgoTo\(/g) || [];
  assert.ok(callers.length >= 5, 'the pins, the queue, the message link and the search all go through goTo');
});

test('opening a conversation, and the button for a new reply, take a window drawn around an old turn back to the newest turns', () => {
  const latest = between('function showLatest() {', 'const turns = document.querySelectorAll');
  assert.match(latest, /windowed\.latest\(here\.id, here\.exchanges\.length\)\) render\(\);/);
});

test('an answered ask whose turn is not drawn is left out instead of landing at an end of the turns that are', () => {
  const asks = between('const place = askPlace(session.exchanges, rec.at);', 'if (next) main.insertBefore(card, next)');
  assert.match(asks, /if \(\(drawnFrom > 0 && place < drawnFrom\) \|\| place >= drawnTo\) continue;/);
});

test('the rows keep the turn that was on screen where it was, and say what they do in numbers', () => {
  const rows = between('function redrawKeeping(change) {', 'const revealTurn =');
  assert.match(rows, /window\.scrollBy\(0, again\.getBoundingClientRect\(\)\.top - top\)/);
  assert.match(rows, /redrawKeeping\(\(\) => windowed\.more\(session\.id, session\.exchanges\.length\)\)/);
  assert.match(rows, /redrawKeeping\(\(\) => windowed\.later\(session\.id, session\.exchanges\.length\)\)/);
  assert.match(rows, /windowed\.latest\(session\.id, session\.exchanges\.length\); render\(\); showLatest\(\);/);
  assert.match(rows, /Math\.min\(windowed\.count, first\)/, 'a step is never more than what is left');
  assert.match(rows, /Math\.min\(windowed\.count, left\)/);
  assert.match(rows, /Go to the latest turn/);
  assert.match(template, /\.earlier \.btn \{ min-height: 44px;/, 'a phone\'s tap target');
});

// ---------------------------------------------------------------- a phone's first look at a long conversation: its newest turns only (hosted.js; build_prototype, "The newest object")

test('the page opens a conversation on its newest turns only on a windowed page, and loads the rest when what is on screen needs the older turns\' words', () => {
  const ensure = between('async function ensure() {', 'function whenReady(show)');
  assert.match(ensure, /hosted\.conversation\(session, \{ newest: windowed\.active && !wholeWanted\(\) \}\)/, 'a page that draws every turn (the laptop\'s) never asks for the newest object');
  const wanted = between('const wholeWanted = () =>', 'const partialHere');
  for (const part of ['state.view !== "reader"', 'state.pinsOpen', 'state.queueOpen', 'look.open', 'Boolean(link.message)']) assert.ok(wanted.includes(part), part);
  const missing = between('function missing() {', 'async function ensure() {');
  assert.match(missing, /if \(session\.partial && wholeWanted\(\)\) return true;/, 'the Documents view, the panels, the search and a message link load the rest before they draw');
});

test('the row above the newest turns of a held-as-newest conversation loads the rest, then draws what the window reaches, and only the conversation on screen is ever held that way', () => {
  const row = between('function earlierRow(session, first) {', 'function laterRow(session, end) {');
  assert.match(row, /if \(session\.partial\) \{/);
  assert.match(row, /wholeThen\(\(\) => \{ if \(drawnFrom >= first\) redrawKeeping\(\(\) => windowed\.more\(session\.id, session\.exchanges\.length\)\); \}\)\.then\(loaded => \{ if \(!loaded\) \{ load\.disabled = false; load\.textContent = "Show earlier turns"; \} \}\)/, 'when loading the rest drew no turn above the first one, the next ones are shown, and a button whose load failed is pressable again');
  assert.match(row, /turns? before this (?:is|are) not loaded/);
  const draw = between('function renderReader(keepTurns = false) {', 'const prev = $("button"');
  assert.match(draw, /for \(const other of data\.sessions\) if \(other\.partial && other !== session\) \{ other\.exchanges = null; delete other\.partial; \}/);
});

test('everything that needs an older turn\'s words loads the rest first: a jump, a link or a pin, the search, the Pins and Queue panels, an opening message', () => {
  const jump = between('function jump(kind, dir) {', '// ---------------------------------------------------------------- going to a turn');
  assert.match(jump, /session\.partial && earlier\.i < session\.partial\.from\) \{ wholeThen\(\(\) => jump\(kind, dir\)\); return; \}/);
  const goTo = between('function goTo(si, index, part, opts, found) {', 'const show = () =>');
  assert.match(goTo, /held\.partial && index < held\.partial\.from/);
  assert.match(goTo, /upgradeWhole\(held\)\.then\(\(\) => \{ hideToast\(\); goTo\(si, index, part, opts, found\); \}/);
  assert.match(between('function openSearch(scope) {', 'const anchor = mainAnchor();'), /if \(partialHere\(\)\) \{ wholeThen\(\(\) => openSearch\(scope\)\); return; \}/);
  assert.match(between('function togglePins() {', 'function paintPins()'), /if \(!state\.pinsOpen && partialHere\(\)\) \{ wholeThen\(\(\) => \{ state\.pinsOpen = true; paintPins\(\); \}\); return; \}/);
  assert.match(between('function toggleQueuePanel() {', 'state.queueOpen = !state.queueOpen;'), /if \(!state\.queueOpen && partialHere\(\)\) \{ wholeThen\(toggleQueuePanel\); return; \}/);
  assert.match(template, /if \(!data\.sessions\[si\]\.exchanges \|\| data\.sessions\[si\]\.partial\) \{  \/\/ a lazy page loads a conversation when it is asked for/, 'an address\'s message is looked for among every turn');
  assert.match(template, /\(!data\.sessions\[i\]\.exchanges \|\| data\.sessions\[i\]\.partial\)/, 'a pin in a conversation held as its newest turns loads the rest to say what it says');
});

test('the rest is loaded where the reader is, and the turns are drawn again from it with the turn they were reading kept in place, so a turn the page then goes to is there', () => {
  const up = between('async function upgradeWhole(session) {', '// Load the older turns of the conversation on screen');
  assert.match(up, /await hosted\.whole\(session\);/);
  assert.match(up, /if \(was && here && here\.id === session\.id && state\.view === "reader"\) \{/);
  assert.match(up, /const anchor = readingAnchor\(\);\s*render\(\);\s*restoreAnchor\(anchor\);/);
  const then = between('async function wholeThen(then) {', 'function missing() {');
  assert.match(then, /await upgradeWhole\(session\)/);
  assert.match(then, /if \(now && now\.id === session\.id\) then\(\);/, 'a reader who went to another conversation meanwhile is not moved');
  assert.match(template, /try \{ await upgradeWhole\(data\.sessions\[si\]\); \}/, 'an address that names a message');
  assert.match(template, /try \{ await upgradeWhole\(data\.sessions\[pinSession\(p\)\]\); \}/, 'a pin');
});
