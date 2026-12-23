'use strict';

// Tests for the page's layout and touch rules (prototype/template.html): where the header starts on a phone, the one column width,
// the jumps in the folded header, the table cue, the readable line length and the 44 px controls. Run from the repo root:
//   node --test setup/transcript-reader/layout.test.js
// The page's own code runs on stand-ins for the browser; the style rules are read from its source. Nothing is served or drawn here.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const PAGE = fs.readFileSync(path.join(__dirname, 'prototype', 'template.html'), 'utf8');
const STYLE = PAGE.slice(PAGE.indexOf('<style>'), PAGE.indexOf('</style>'));
const fnBody = (fn) => PAGE.slice(PAGE.indexOf('function ' + fn + '('), PAGE.indexOf('\n  }\n', PAGE.indexOf('function ' + fn + '(')) + 5);

// ---- the header's first state: a remembered choice wins, else the width decides ----

// The page's own lines that read the choice and the width, run with a stand-in for each.
function startup({ phone, kept, broken = false }) {
  const from = PAGE.indexOf('const narrow = matchMedia(');
  const to = PAGE.indexOf('state.barOpen = barChoice === null', from);
  const source = PAGE.slice(from, PAGE.indexOf('\n', to));
  const state = { barOpen: true };
  const localStorage = { getItem: (key) => { if (broken) throw new Error('no storage'); return key === 'tr-bar' ? kept : null; } };
  const matchMedia = (query) => ({ matches: query === '(max-width: 440px)' ? phone : false, addEventListener() {} });
  return vm.runInNewContext(source + '\n({ barOpen: state.barOpen, barChoice })', { state, localStorage, matchMedia });
}

test('a phone opens with the header folded and a wide screen with it open, when nothing was chosen', () => {
  assert.equal(startup({ phone: true, kept: null }).barOpen, false);
  assert.equal(startup({ phone: false, kept: null }).barOpen, true);
});

test('what was chosen in this browser wins over the width, on a phone and off it', () => {
  assert.equal(startup({ phone: true, kept: '1' }).barOpen, true, 'opened on a phone and remembered');
  assert.equal(startup({ phone: false, kept: '0' }).barOpen, false, 'folded on a wide screen and remembered');
  assert.equal(startup({ phone: true, kept: '0' }).barOpen, false);
  assert.equal(startup({ phone: false, kept: '1' }).barOpen, true);
});

test('a browser that keeps nothing (or throws) gets the width\'s default, and a value it does not know is no choice', () => {
  assert.equal(startup({ phone: true, kept: null, broken: true }).barOpen, false);
  assert.equal(startup({ phone: false, kept: null, broken: true }).barOpen, true);
  assert.equal(startup({ phone: true, kept: 'maybe' }).barChoice, null);
});

test('only the owner\'s own tap keeps a choice; the width\'s default never does, and a turned phone follows it until a choice is made', () => {
  const body = fnBody('setBarOpen');
  assert.match(body, /setBarOpen\(open, chosen = true\)/);
  assert.match(body, /if \(chosen\) \{\s*barChoice = open;\s*try \{ localStorage\.setItem\("tr-bar", open \? "1" : "0"\); \}/);
  assert.match(PAGE, /narrow\.addEventListener\("change", \(\) => \{ if \(barChoice === null\) setBarOpen\(!narrow\.matches, false\); \}\);/);
  assert.match(PAGE, /document\.getElementById\("bar-toggle"\)\.addEventListener\("click", \(\) => \{ if \(look\.open\) closeSearch\(\); else setBarOpen\(!state\.barOpen\); \}\);/);
  assert.match(PAGE, /document\.getElementById\("crumb"\)\.addEventListener\("click", \(\) => \{ if \(look\.open\) closeSearch\(\); else setBarOpen\(true\); \}\);/);
});

test('nothing else opens or folds the header, so an HTML file on a phone keeps whatever the header was', () => {
  const writes = PAGE.match(/state\.barOpen = /g) || [];
  assert.equal(writes.length, 2, 'the start-up line and setBarOpen only');
});

// ---- one column width, with room for a side menu ----

test('the header, the conversation and the message bar share one width variable: 44rem, 76rem on Documents', () => {
  assert.match(STYLE, /--col: 44rem; --col-doc: 76rem; --rail: 0px;/);
  assert.match(STYLE, /\.bar-inner \{ max-width: var\(--col\);/);
  assert.match(STYLE, /\n {2}main \{ max-width: var\(--col\);/);
  assert.match(STYLE, /\.dock-inner \{ max-width: var\(--col\);/);
  assert.match(STYLE, /\.docmode \{ --col: var\(--col-doc\); \}/);
  assert.doesNotMatch(STYLE, /27rem/, 'no column of 432 px left');
});

test('a side menu can take the right edge: the page, the message bar and the new-reply pill all leave --rail', () => {
  assert.match(STYLE, /body \{ padding-right: var\(--rail\); \}/);
  assert.match(STYLE, /\.dock \{ position: fixed; left: 0; right: var\(--rail\);/);
  assert.match(STYLE, /\.new-reply \{ position: fixed; left: calc\(\(100% - var\(--rail\)\) \/ 2\);/);
});

// ---- the readable line ----

test('prose stops at --measure (35rem, about 75 characters) in a reply and in a document; tables and code keep the whole box', () => {
  assert.match(STYLE, /--measure: 35rem;/);
  const rule = STYLE.match(/\.md > :is\(([^)]*)\) \{ max-width: var\(--measure\); \}/);
  assert.ok(rule, 'one rule for the prose elements');
  for (const tag of ['p', 'ul', 'ol', 'blockquote', 'hr', 'h1', 'h6']) assert.ok(rule[1].split(', ').includes(tag), tag);
  for (const tag of ['table', 'pre', 'div']) assert.ok(!rule[1].split(', ').includes(tag), tag + ' is not capped');
});

test('a document\'s contents list sits beside it from 1180 px, opened, and above it folded below that', () => {
  assert.match(STYLE, /@media \(min-width: 1180px\) \{\s*\.docview \{ display: grid; grid-template-columns: minmax\(0, calc\(var\(--measure\) \+ 36px\)\) minmax\(12rem, 16rem\);/);
  assert.match(PAGE, /const sideToc = matchMedia\("\(min-width: 1180px\)"\);/);
  assert.equal((PAGE.match(/toc\.open = tocKeep\.opened\(key, sideToc\.matches\);/g) || []).length, 1, 'opened on draw beside the file, else as the owner left it');
  assert.equal((PAGE.match(/toc\.open = sideToc\.matches; tocKeep\.set\(key, toc\.open\);/g) || []).length, 1, 'kept open after a jump beside the file, closed on a phone, and remembered');
  assert.match(PAGE, /sideToc\.addEventListener\("change", \(\) => \{ if \(state\.view === "doc"\) render\(\); \}\);/);
});

// ---- the table cue ----

// The page's tableCue on stand-ins: an element with a class list, children and the scroll numbers of a table box.
function cueWorld() {
  const make = (cls) => ({ cls, kids: [], classList: { set: new Set(), toggle(name, on) { if (on) this.set.add(name); else this.set.delete(name); } }, append(...kids) { for (const kid of kids) { this.kids.push(kid); kid.parent = this; } }, replaceWith(node) { this.replacedBy = node; } });
  const observed = [];
  const sandbox = { $: (tag, cls) => make(cls), ResizeObserver: class { constructor(fn) { this.fn = fn; } observe() { observed.push(this.fn); } }, window: {}, requestAnimationFrame: (fn) => fn() };
  sandbox.window.ResizeObserver = sandbox.ResizeObserver;
  vm.runInNewContext(fnBody('tableCue') + '\nthis.tableCue = tableCue;', sandbox);
  const table = (scrollWidth, clientWidth) => {
    const wrap = { scrollWidth, clientWidth, scrollLeft: 0, listeners: {}, replaceWith(node) { this.replacedBy = node; }, addEventListener(name, fn) { this.listeners[name] = fn; } };
    sandbox.tableCue(wrap);
    return { wrap, cue: wrap.replacedBy, scrollTo(x) { wrap.scrollLeft = x; wrap.listeners.scroll(); }, resize: () => observed.forEach((fn) => fn()) };
  };
  return { table, classes: (t) => [...t.cue.classList.set].sort() };
}

test('a table wider than its box shows a cue on the right, then on both edges, then only on the left at the end', () => {
  const { table, classes } = cueWorld();
  const t = table(700, 400);
  assert.equal(t.cue.kids[0], t.wrap, 'the scrolling box sits inside the one that carries the cue');
  assert.deepEqual(t.cue.kids.slice(1).map((k) => k.cls), ['cue l', 'cue r'], 'with the two edges beside it');
  t.resize();
  assert.deepEqual(classes(t), ['more-r']);
  t.scrollTo(150);
  assert.deepEqual(classes(t), ['more-l', 'more-r']);
  t.scrollTo(300);
  assert.deepEqual(classes(t), ['more-l'], 'the right edge is reached');
});

test('a table that fits shows no cue, and one that stops fitting when the window narrows gets it', () => {
  const { table, classes } = cueWorld();
  const t = table(400, 400);
  t.resize();
  assert.deepEqual(classes(t), []);
  t.wrap.clientWidth = 300;
  t.resize();
  assert.deepEqual(classes(t), ['more-r']);
});

test('the cue is drawn on a box around the table so it stays put while the table scrolls, and never takes a tap', () => {
  assert.match(STYLE, /\.table-cue \{ position: relative;/);
  assert.match(STYLE, /\.table-cue \.cue \{[^}]*pointer-events: none;/);
  assert.match(STYLE, /\.table-cue\.more-l \.cue\.l, \.table-cue\.more-r \.cue\.r \{ display: block; \}/);
  assert.match(PAGE, /box\.querySelectorAll\("\.table-wrap"\)\.forEach\(tableCue\);/, 'every drawn table, in a reply and in a document');
});

// ---- the folded header and touch ----

test('the folded header has the three jumps, and they are the pills\' own function', () => {
  const title = PAGE.match(/<div class="title">(.*?)<\/div>/s)[1];
  for (const id of ['jump-prev', 'jump-next', 'jump-ask']) assert.match(title, new RegExp(`<button class="jump[^"]*" id="${id}" type="button" aria-label="[^"]+" title="[^"]+">`));
  assert.match(PAGE, /getElementById\("jump-prev"\)\.addEventListener\("click", \(\) => jump\("captain", -1\)\);/);
  assert.match(PAGE, /getElementById\("jump-next"\)\.addEventListener\("click", \(\) => jump\("captain", 1\)\);/);
  assert.match(PAGE, /getElementById\("jump-ask"\)\.addEventListener\("click", \(\) => jump\("needs", 1\)\);/);
  assert.match(fnBody('paintBar'), /\.hidden = state\.view !== "reader" \|\| !turns;/, 'only on a conversation with turns (the cases are run below)');
  assert.match(STYLE, /\.bar\.collapsed \.jump:not\(\[hidden\]\) \{ display: block; \}/, 'only while folded');
});

test('on a phone\'s width the folded header is two lines, and the sync line stays out of it unless it warns', () => {
  const block = STYLE.match(/@media \(max-width: 640px\) \{([\s\S]*?)\n {2}\}/)[1];
  assert.match(block, /\.bar\.collapsed \.title \{ flex-wrap: wrap;/);
  assert.match(block, /\.bar\.collapsed \.title::after \{ content: ""; order: 6; flex: 0 0 100%; height: 0; \}/, 'the break');
  assert.match(block, /\.bar\.collapsed \.asof:not\(\.stale\) \{ display: none; \}/);
  assert.match(block, /\.bar\.searching \.title::after/, 'a search has the one line');
});

test('every control of the header is 44 px where the screen is touched', () => {
  const blocks = [...STYLE.matchAll(/@media \(pointer: coarse\) \{([\s\S]*?)\n {2}\}/g)].map((m) => m[1]);
  const block = blocks.find((b) => b.includes('.bar .tab'));
  assert.ok(block, 'one block for the header');
  const rule = (selector) => { const hit = block.split('\n').find((line) => line.includes(selector)); assert.ok(hit, selector); return hit; };
  assert.match(rule('.bar :is(.view-btn, .bar-toggle, .search-toggle, .star-btn, .crumb-star)'), /width: 44px; height: 44px/);
  assert.match(rule('.bar.collapsed .to-sheet'), /width: 44px; height: 44px/, 'the icon');
  assert.match(rule('.bar .to-sheet {'), /min-height: 44px/, 'the text link of the open header');
  assert.match(rule('.bar :is(.follow-quick, .jump)'), /height: 44px; min-width: 44px/);
  assert.match(rule('.bar .crumb {'), /min-height: 44px/);
  assert.match(rule('.bar :is(.crumb-session, .crumb-doc, .controls select)'), /height: 44px/);
  assert.match(rule('.bar .tab, .bar .btn'), /min-height: 44px/, 'tabs, pills, Pins, Follow Herdr and the search chips');
  assert.match(rule('.bar .asof button.sync'), /min-height: 44px/);
  assert.match(rule('.bar .asof a.offline-link'), /min-height: 44px/);
  assert.match(rule('.search-row input'), /height: 44px/);
  assert.match(rule('.search-row button'), /height: 44px; min-width: 44px/);
  assert.match(rule('.pin-item, .pin-x'), /min-height: 44px/);
  assert.match(rule('.bar.collapsed .view-btn::after'), /content: none/, 'the icons are 44 px themselves, not by a larger tap area');
});

// ---- a conversation that is still loading (rows Q0a of the native reader tracking) ----
// A lazy page (the lite page, the hosted copy) holds a conversation as `exchanges: null` until its object has been read, and draws "Loading…"
// meanwhile (render, missing, whenReady). Whatever else runs in that time must not read the turns: the Pins, Queue and Search buttons paint the
// header, and the keys j, k and n jump. The page's own paintBar and jump run here on stand-ins.

function paintBarOn({ exchanges, view = 'reader' }) {
  const elements = {};
  const element = () => ({ hidden: false, title: '', textContent: '', offsetHeight: 40, attrs: {}, classList: { toggle() {} }, setAttribute(name, value) { this.attrs[name] = String(value); }, getAttribute(name) { return name in this.attrs ? this.attrs[name] : ''; }, style: { setProperty() {} } });
  const none = () => {};
  const sandbox = {
    String, Boolean,
    document: { getElementById: (id) => (elements[id] = elements[id] || element()), documentElement: { style: { setProperty() {} } } },
    state: { view, barOpen: true, session: 0, doc: null, follow: false },
    look: { open: false },
    data: { sessions: [{ id: 'a', exchanges }], documents: null },
    WATCH: false, canLive: true, followedHerdr: () => 'a pane', sessionName: () => 'a name',
    paintTitle: none, fillSessions: none, fillDocuments: none, paintStar: none, paintViewIcons: none, paintTasksLink: none, paintTasksQuick: none, paintPinsIcon: none, paintQueueIcon: none, paintHiddenIcon: none,
  };
  vm.runInNewContext(fnBody('paintBar') + '\npaintBar()', sandbox);
  return ['jump-prev', 'jump-next', 'jump-ask'].map((id) => elements[id].hidden);
}

test('the folded header paints while the open conversation is still loading, with the three jumps hidden', () => {
  assert.deepEqual(paintBarOn({ exchanges: null }), [true, true, true], 'still loading: there are no turns to go between');
  assert.deepEqual(paintBarOn({ exchanges: [] }), [true, true, true], 'loaded, with no turns');
  assert.deepEqual(paintBarOn({ exchanges: [{}, {}, {}] }), [false, false, false], 'loaded, with turns');
  assert.deepEqual(paintBarOn({ exchanges: [{}], view: 'doc' }), [true, true, true], 'the jumps belong to the conversation view');
});

test('the keys j, k and n do nothing while the open conversation is still loading', () => {
  // `reached` lists what the function asked the page for: a conversation that is loaded goes on to measure the header, one that is loading must not.
  const jumpOn = (exchanges, kind, dir) => {
    const reached = [];
    const sandbox = {
      data: { sessions: [{ id: 'a', exchanges }] }, state: { session: 0 }, drawnFrom: 0, drawnTo: 0, atBottom: () => true, windowed: {}, render() {}, wholeThen() {},
      partGone: () => false, isOpen: () => true, window: { scrollBy() {}, scrollTo() {}, scrollY: 0 },
      document: { getElementById: (id) => { reached.push(id); return { offsetHeight: 40 }; } },
    };
    vm.runInNewContext(fnBody('jump') + `\njump(${JSON.stringify(kind)}, ${dir})`, sandbox);
    return reached;
  };
  for (const [kind, dir] of [['captain', 1], ['captain', -1], ['needs', 1]]) {
    assert.deepEqual(jumpOn(null, kind, dir), [], `${kind} ${dir}: loading, nothing is read`);
    assert.deepEqual(jumpOn([], kind, dir), ['bar'], `${kind} ${dir}: loaded, it goes on to the header`);
  }
});

// The two other places that read the turns of the conversation on screen while it may still be loading: a build that lands (the poll, Sync) and
// the cards of an answered ask (the permissions poll). Their own code runs here on stand-ins, with the page's own askPlace.
const { askPlace } = vm.runInNewContext(fs.readFileSync(path.join(__dirname, 'prototype', 'askcards.js'), 'utf8') + '\n({ askPlace })');

function applyPayloadOn({ before, after }) {
  const calls = { newer: 0 };
  const sandbox = {
    Array, String,
    data: { sessions: [{ id: 'a', exchanges: before }], generated: 1 },
    state: { session: 0, view: 'reader', open: {} },
    link: { closing: null, newer: false },
    document: { getElementById: () => ({ offsetHeight: 40 }) },
    readingAnchor: () => ({ top: null, bottom: false }), firstTurn: () => null, mergeBrowsed() {}, moveTurns: () => ({}), setAddress() {}, render() {},
    turnsUnchanged: () => true, restoreAnchor() {}, placeNewReply() { calls.newer++; }, followTurns: (was, now, open) => open,
  };
  const payload = { sessions: [{ id: 'a', exchanges: after }], generated: 2 };
  vm.runInNewContext(fnBody('applyPayload') + '\napplyPayload(payload)', Object.assign(sandbox, { payload }));
  return { newer: sandbox.link.newer, placed: calls.newer };
}

test('a newer build that lands while the open conversation is still loading draws it, and does not call a load a new reply', () => {
  // The conversation was null (loading) when the build landed, and the build holds it loaded: nothing throws and no "new reply" pill is raised.
  assert.deepEqual(applyPayloadOn({ before: null, after: [{ reply_words: 3 }, { reply_words: 4 }] }), { newer: false, placed: 0 });
  assert.deepEqual(applyPayloadOn({ before: null, after: null }), { newer: false, placed: 0 }, 'a load that failed, then a build that has none either');
  // The cases that were right stay right.
  assert.deepEqual(applyPayloadOn({ before: [{ reply_words: 3 }], after: [{ reply_words: 3 }, { reply_words: 4 }] }), { newer: true, placed: 1 }, 'a loaded conversation that got a turn');
  assert.deepEqual(applyPayloadOn({ before: [{ reply_words: 3 }], after: [{ reply_words: 3 }] }), { newer: false, placed: 0 }, 'one that did not change');
});

// A context summary's line can move above the running turn when that turn writes on, so the next build holds the turn one place further down.
test('a turn that moved one place down keeps the reading place and what was opened in it', () => {
  const turns = (...uids) => ({ id: 'a', exchanges: uids.map((uid) => ({ uid })) });
  const before = turns('u1', 'u2', 'line'), after = turns('u1', 'line', 'u2'), scrolled = [];
  const node = (id, top) => ({ id, getBoundingClientRect: () => ({ top, bottom: top + 100 }) });
  let nodes = [node('ex-0', -400), node('ex-1', 30)];  // the line has no id of its own on the page
  const sandbox = {
    Array, String, Number, Map, Set, RegExp,
    data: { sessions: [before] }, state: { session: 0 },
    window: { innerHeight: 800, scrollY: 0, scrollBy: (x, y) => scrolled.push(y), scrollTo: () => scrolled.push('to') },
    document: { documentElement: { scrollHeight: 5000 }, getElementById: (id) => (id === 'bar' ? { offsetHeight: 40 } : nodes.find((n) => n.id === id) || null), querySelectorAll: () => nodes },
  };
  // (turnsOf is one line, so its body runs on to the end of followTurns)
  const page = vm.runInNewContext(fnBody('readingAnchor') + fnBody('restoreAnchor') + fnBody('turnsOf') + '\n({ readingAnchor, restoreAnchor, followTurns })', sandbox);
  const anchor = page.readingAnchor();
  sandbox.data.sessions = [after];
  nodes = [node('ex-0', -400), node('ex-2', 90)];
  page.restoreAnchor(anchor);
  assert.deepEqual(scrolled, [60], 'the turn being read is put back where it was, not the page top');
  assert.deepEqual([...page.followTurns(before, after, new Set(['a:1:run:0', 'a:0', 'b:1']))], ['a:2:run:0', 'a:0', 'b:1']);
});

function paintAsksOn({ exchanges, rec }) {
  const placed = [];
  const main = { querySelectorAll: () => ({ forEach() {} }), querySelector: () => ({}), append: (card) => placed.push(['end', card.state]), insertBefore: (card, next) => placed.push([next, card.state]) };
  const sandbox = {
    Array,
    document: { getElementById: (id) => (id === 'main' ? main : { closest: () => id }) },
    state: { view: 'reader', session: 0 }, data: { sessions: [{ id: 'a', exchanges }] }, drawnFrom: 0, drawnTo: 2,
    holdAskFocus() {}, giveAskFocus() {}, renderDock() {}, asksHere: () => [rec], askKind: () => 'permission', askCard: (r) => r, dialogCard: (r) => r, askPlace,
  };
  vm.runInNewContext(fnBody('paintAsks') + '\npaintAsks()', sandbox);
  return placed;
}

test('the cards of asks are drawn while the open conversation is still loading: an open one at the end, an answered one not at all', () => {
  const open = { state: 'open', at: 15 };
  const answered = { state: 'allowed', at: 15 };
  assert.deepEqual(paintAsksOn({ exchanges: null, rec: open }), [['end', 'open']], 'an open ask still shows');
  assert.deepEqual(paintAsksOn({ exchanges: null, rec: answered }), [], 'an answered one has no turn to follow yet');
  // The same cards on a conversation that is loaded stay where they were.
  assert.deepEqual(paintAsksOn({ exchanges: [{ at: 10 }, { at: 20 }], rec: answered }), [['ex-1', 'allowed']], 'an answered ask goes before the turn after its own');
});

// ---- the message box at a narrow width (row Q0b) ----

test('the message box ends a placeholder it cannot fit with an ellipsis, on the box itself', () => {
  const box = STYLE.match(/^ {2}\.dock textarea \{([^}]*)\}/m);
  assert.ok(box, 'the rule of the box');
  // An engine reads text-overflow for a textarea's placeholder from the textarea, not from ::placeholder: at 300 pt the name was cut hard ("Message Alp").
  assert.match(box[1], /text-overflow: ellipsis;/);
  assert.match(STYLE, /\.dock textarea::placeholder \{ white-space: nowrap;/, 'one line, as an earlier fix made it');
});
