'use strict';

// Tests for commenting on a passage inside an HTML file's frame: the script the server adds to the file (prototype/htmlframe.js) and what the reader page does with what it says
// (prototype/htmlselect.js). Run from the repo root:
//   node --test setup/transcript-reader/htmlselect.test.js
// Both run in a bare sandbox: no browser, no server. The frame script gets a small made-up document (headings, a selection, timers you wind by hand); the files, words and
// sizes below are invented.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const FRAME = fs.readFileSync(path.join(__dirname, 'prototype', 'htmlframe.js'), 'utf8');
const page = vm.runInNewContext(fs.readFileSync(path.join(__dirname, 'prototype', 'htmlselect.js'), 'utf8') + '\nhtmlSelect', { URL });  // URL: what a browser gives the page
const plain = (value) => JSON.parse(JSON.stringify(value));

// ---------------------------------------------------------------- the script in the frame

// A frame with a made-up document. nodes carry an order (their place in the document); a heading is { order, text, shown }; the selection is { text, at: a node's order, rect }.
function frame({ headings = [], parent = {}, selection = null, active = null, pathname = '/api/transcript-reader/html/KEY/plan.html' } = {}) {
  const posts = [];
  const listeners = [];
  const timers = new Map();
  let nextTimer = 1;
  const state = { headings, selection, active, compares: 0 };
  const node = (order, text, shown = true) => ({
    order, textContent: text, nodeType: 1, getClientRects: () => (shown ? [{}] : []),
    compareDocumentPosition(other) { state.compares += 1; return other.order > order ? 4 : other.order < order ? 2 : 0; },
  });
  const listFor = () => state.headings.map((h) => node(h.order, h.text, h.shown !== false));
  const context = {
    location: { pathname },
    getSelection: () => (state.selection ? {
      rangeCount: 1, isCollapsed: state.selection.collapsed === true, toString: () => state.selection.text,
      getRangeAt: () => ({ startContainer: { nodeType: 3, order: state.selection.at }, startOffset: 0, getBoundingClientRect: () => { const [left, top, right, bottom] = state.selection.rect || [10, 20, 110, 40]; return { left, top, right, bottom }; } }),
    } : { rangeCount: 0, isCollapsed: true, toString: () => '' }),
    addEventListener: (type, fn, capture) => listeners.push({ target: 'window', type, fn, capture }),
    setTimeout: (fn, ms) => { const id = nextTimer++; timers.set(id, { fn, ms }); return id; },
    clearTimeout: (id) => timers.delete(id),
    requestAnimationFrame: (fn) => { const id = nextTimer++; timers.set(id, { fn, ms: 16 }); return id; },
    document: {
      addEventListener: (type, fn, capture) => listeners.push({ target: 'document', type, fn, capture }),
      querySelectorAll: () => listFor(),
      get activeElement() { return state.active; },
    },
  };
  context.window = context;
  context.parent = parent === 'self' ? context : parent.postMessage ? parent : { postMessage: (message, target) => posts.push({ message: plain(message), target }) };
  vm.createContext(context);
  vm.runInContext(FRAME, context);
  const world = {
    posts, state, listeners,
    fire(target, type, event = {}) { for (const l of listeners.filter((x) => x.target === target && x.type === type)) l.fn({ preventDefault() { event.prevented = true; }, ...event }); return event; },
    // Winds every pending timer once (a timer set while running waits for the next call).
    wind() { const due = [...timers.entries()]; timers.clear(); for (const [, t] of due) t.fn(); return due.length; },
    pending: () => [...timers.values()].map((t) => t.ms),
    select(sel) { state.selection = sel; },
    settle() { world.fire('document', 'selectionchange'); world.wind(); },
  };
  return world;
}

const HEADS = [{ order: 10, text: 'Overview' }, { order: 30, text: 'Search results' }, { order: 50, text: 'Open questions' }];

test('a frame with a selection says what is selected, the heading above it, where it is and which page: once, to its parent', () => {
  const f = frame({ headings: HEADS });
  assert.equal(f.posts.length, 0, 'nothing is said until something is selected');
  f.select({ text: 'the list moves down', at: 35, rect: [12, 300, 212, 322] });
  f.settle();
  assert.equal(f.posts.length, 1);
  assert.deepEqual(f.posts[0].message, { reader: 'reader-html-selection', text: 'the list moves down', section: 'Search results', page: '/api/transcript-reader/html/KEY/plan.html', rect: [12, 300, 212, 322] });
  assert.equal(f.posts[0].target, '*', 'the frame has no origin of its own to name, and only the reader page can frame it');
  f.settle();
  assert.equal(f.posts.length, 1, 'the same selection is not said again');
});

test('the section is the nearest heading at or above where the selection starts, none when there is none', () => {
  const at = (order) => { const f = frame({ headings: HEADS }); f.select({ text: 'words', at: order }); f.settle(); return f.posts[0].message.section; };
  assert.equal(at(5), '', 'above every heading');
  assert.equal(at(11), 'Overview', 'inside the heading itself');
  assert.equal(at(20), 'Overview');
  assert.equal(at(31), 'Search results');
  assert.equal(at(49), 'Search results');
  assert.equal(at(51), 'Open questions', 'below the last');
  assert.equal(frame({ headings: [] }).state.headings.length, 0);
  const none = frame({ headings: [] }); none.select({ text: 'words', at: 9 }); none.settle();
  assert.equal(none.posts[0].message.section, '', 'a page with no heading has no section');
});

test('a heading that is not drawn or has no words is passed over for the one above it; its words are cleaned and cut', () => {
  const f = frame({ headings: [{ order: 10, text: 'First' }, { order: 20, text: 'Hidden one', shown: false }, { order: 30, text: '  \n ' }, { order: 40, text: 'Spaced\n   out\u0007 words' }, { order: 60, text: 'x'.repeat(500) }] });
  f.select({ text: 'words', at: 25 }); f.settle();
  assert.equal(f.posts[0].message.section, 'First', 'a hidden heading and an empty one are not the section');
  f.select({ text: 'more words', at: 45 }); f.settle();
  assert.equal(f.posts[1].message.section, 'Spaced out words', 'runs of space and control characters become one space');
  f.select({ text: 'last words', at: 70 }); f.settle();
  assert.equal(f.posts[2].message.section.length, 200, 'a long heading is cut');
});

test('finding the heading in a long document asks about a few headings, not all of them', () => {
  const headings = Array.from({ length: 20000 }, (_, i) => ({ order: 10 + i * 10, text: `Heading ${i}` }));
  const f = frame({ headings });
  f.select({ text: 'words', at: 10 + 12345 * 10 + 5 });
  f.settle();
  assert.equal(f.posts[0].message.section, 'Heading 12345');
  assert.ok(f.state.compares < 40, `${f.state.compares} comparisons`);
});

test('the words are cleaned and cut like a quote; nothing is posted for a selection with no words', () => {
  const f = frame({ headings: HEADS });
  f.select({ text: 'a\u0000b\u0007c\n\n  d\t\te\u2028f', at: 20 }); f.settle();
  assert.equal(f.posts[0].message.text, 'a b c d e f');
  f.select({ text: 'word '.repeat(20000), at: 20 }); f.settle();
  assert.ok(f.posts[1].message.text.length <= 2000 && f.posts[1].message.text.startsWith('word word'), 'a select-all is cut, not sent whole');
  f.select({ text: '  \n\t ', at: 20 }); f.settle();
  assert.deepEqual(f.posts[2].message, { reader: 'reader-html-selection', text: '' }, 'only space selected is no selection');
  f.select({ text: '<img src=x onerror=alert(1)>', at: 20 }); f.settle();
  assert.equal(f.posts[3].message.text, '<img src=x onerror=alert(1)>', 'markup stays words: the page never draws it as HTML');
});

test('the selection going is said once; a new selection, or the same words in another place, is said again', () => {
  const f = frame({ headings: HEADS });
  f.select({ text: 'one', at: 20, rect: [0, 0, 10, 10] }); f.settle();
  f.select({ text: 'one', at: 20, rect: [0, -50, 10, -40] }); f.fire('window', 'scroll'); f.wind();
  assert.equal(f.posts.length, 2, 'scrolling moved the words, so their place is said again');
  assert.deepEqual(f.posts[1].message.rect, [0, -50, 10, -40]);
  f.select({ text: 'one', at: 20, collapsed: true }); f.settle();
  assert.deepEqual(f.posts[2].message, { reader: 'reader-html-selection', text: '' });
  f.settle();
  assert.equal(f.posts.length, 3, 'a selection that stays gone is not said again');
  f.fire('window', 'scroll'); f.wind(); f.fire('window', 'resize'); f.wind();
  assert.equal(f.posts.length, 3, 'with no selection a scroll or a resize says nothing');
});

test('a change waits for the selection to settle: a flurry of changes is one report', () => {
  const f = frame({ headings: HEADS });
  f.select({ text: 'a', at: 20 });
  for (let i = 0; i < 5; i++) f.fire('document', 'selectionchange');
  assert.deepEqual(f.pending(), [120], 'one timer waits, the last change restarted it');
  f.wind();
  assert.equal(f.posts.length, 1);
});

test('a drag is not reported until the mouse is released; a button released elsewhere ends it too', () => {
  const f = frame({ headings: HEADS });
  f.fire('window', 'mousedown', { button: 0 });
  f.select({ text: 'half a sent', at: 20 }); f.settle();
  assert.equal(f.posts.length, 0, 'the drag is going on');
  f.select({ text: 'half a sentence', at: 20 }); f.settle();
  assert.equal(f.posts.length, 0);
  f.fire('window', 'mouseup'); f.wind();
  assert.equal(f.posts.length, 1);
  assert.equal(f.posts[0].message.text, 'half a sentence');
  // a release the frame never saw (outside it, or taken by a context menu): the next move with no button down ends the drag
  const g = frame({ headings: HEADS });
  g.fire('window', 'mousedown', { button: 0 });
  g.select({ text: 'dragged', at: 20 }); g.settle();
  assert.equal(g.posts.length, 0);
  g.fire('window', 'mousemove', { buttons: 1 }); g.wind();
  assert.equal(g.posts.length, 0, 'still held');
  g.fire('window', 'mousemove', { buttons: 0 }); g.wind();
  assert.equal(g.posts.length, 1);
  // a right button does not start a drag
  const h = frame({ headings: HEADS });
  h.fire('window', 'mousedown', { button: 2 });
  h.select({ text: 'menu', at: 20 }); h.settle();
  assert.equal(h.posts.length, 1);
});

test('a click that empties the selection is said at once, even in a drag', () => {
  const f = frame({ headings: HEADS });
  f.select({ text: 'one', at: 20 }); f.settle();
  f.fire('window', 'mousedown', { button: 0 });
  f.select({ text: '', at: 20, collapsed: true }); f.settle();
  assert.deepEqual(f.posts.map((p) => p.message.text), ['one', '']);
});

test('keys that move the selection are reported; a text field of the file is not words of the page', () => {
  const f = frame({ headings: HEADS });
  f.select({ text: 'one', at: 20 });
  f.fire('window', 'keyup', { key: 'a' }); assert.equal(f.pending().length, 0, 'a letter is not a selection');
  f.fire('window', 'keyup', { key: 'ArrowRight', shiftKey: true }); assert.deepEqual(f.pending(), [0]);
  f.wind();
  assert.equal(f.posts.length, 1);
  const g = frame({ headings: HEADS, active: { tagName: 'TEXTAREA' } });
  g.select({ text: 'typed in the page', at: 20 }); g.settle();
  assert.equal(g.posts.length, 0, 'words selected in a text field of the file are the file\'s own');
  const h = frame({ headings: HEADS, active: { tagName: 'DIV', isContentEditable: true } });
  h.select({ text: 'typed in the page', at: 20 }); h.settle();
  assert.equal(h.posts.length, 0);
});

test('Cmd+Enter or Ctrl+Enter with words selected says so, with the words, and keeps the key from doing anything else', () => {
  const f = frame({ headings: HEADS });
  f.select({ text: 'one', at: 35 });
  for (const key of [{ metaKey: true }, { ctrlKey: true }]) {
    const event = f.fire('window', 'keydown', { key: 'Enter', target: { tagName: 'P' }, ...key });
    assert.equal(event.prevented, true);
  }
  assert.equal(f.posts.length, 2);
  assert.equal(f.posts[0].message.comment, true);
  assert.equal(f.posts[0].message.text, 'one');
  assert.equal(f.posts[0].message.section, 'Search results');
  // the same rule as the page's own key (commentkey.js): not with Shift or Alt, not repeating, not composing, not in a field
  const before = f.posts.length;
  for (const key of [{ metaKey: true, shiftKey: true }, { metaKey: true, altKey: true }, { metaKey: true, repeat: true }, { metaKey: true, isComposing: true }, { ctrlKey: true, target: { tagName: 'INPUT' } }, { key: 'Enter' }, { metaKey: true, key: 'a' }]) {
    const event = f.fire('window', 'keydown', { key: 'Enter', target: { tagName: 'P' }, ...key });
    assert.notEqual(event.prevented, true, JSON.stringify(key));
  }
  assert.equal(f.posts.length, before);
  const none = frame({ headings: HEADS });
  const event = none.fire('window', 'keydown', { key: 'Enter', metaKey: true, target: { tagName: 'P' } });
  assert.equal(none.posts.length, 0, 'nothing selected: the key is the file\'s own');
  assert.notEqual(event.prevented, true);
});

test('opened alone in a tab there is no reader page to tell: the script does nothing at all', () => {
  const f = frame({ headings: HEADS, parent: 'self' });
  assert.equal(f.listeners.length, 0);
});

test('a page that cannot be told (the post throws) is not a page that breaks', () => {
  const f = frame({ headings: HEADS, parent: { postMessage() { throw new Error('the parent is gone'); } } });
  f.select({ text: 'one', at: 20 });
  assert.doesNotThrow(() => f.settle());
});

// ---------------------------------------------------------------- what the page does with it

test('a message is read into plain facts; the words are cleaned and cut, and a message of another kind is no message', () => {
  const ok = { reader: 'reader-html-selection', text: 'the list  moves\n down', section: 'Search results', page: '/api/transcript-reader/html/K/plan.html', rect: [1, 2, 3, 4] };
  assert.deepEqual(plain(page.read(ok)), { text: 'the list moves down', section: 'Search results', page: '/api/transcript-reader/html/K/plan.html', rect: [1, 2, 3, 4], comment: false });
  assert.equal(page.read({ ...ok, comment: true }).comment, true);
  assert.equal(page.read({ ...ok, comment: 'yes' }).comment, false, 'only true is true');
  for (const other of [null, undefined, 0, 'reader-html-selection', [], {}, { reader: 'something-else', text: 'x' }, { text: 'x' }]) assert.equal(page.read(other), null, JSON.stringify(other));
  assert.deepEqual(plain(page.read({ reader: 'reader-html-selection', text: '  ' })), { text: '' }, 'no words: the selection is gone');
  assert.deepEqual(plain(page.read({ reader: 'reader-html-selection', text: 7 })), { text: '' }, 'words that are not a string are no words');
  assert.deepEqual(plain(page.read({ reader: 'reader-html-selection', text: { toString: () => 'x' } })), { text: '' });
});

test('every field is untrusted: lengths are capped, control characters go, markup stays text, numbers must be numbers', () => {
  const read = (extra) => page.read({ reader: 'reader-html-selection', text: 'words', ...extra });
  assert.equal(read({ text: 'a'.repeat(100000) }).text.length, 2000);
  assert.equal(read({ section: 'h'.repeat(5000) }).section.length, 200);
  assert.equal(read({ section: 'A\u0000B\u0085d' }).section, 'A B d', 'control characters become a space');
  assert.equal(read({ section: '<b onclick=x>Bold</b>' }).section, '<b onclick=x>Bold</b>', 'no HTML is made of it here: it is drawn only as text');
  assert.equal(read({ section: 7 }).section, '');
  assert.equal(read({ section: { a: 1 } }).section, '');
  assert.equal(read({ page: 'p'.repeat(5000) }).page.length, 900);
  assert.equal(read({ page: 7 }).page, '');
  assert.equal(read({ rect: [1, 2, 3] }).rect, null);
  assert.equal(read({ rect: [1, 2, 3, 4, 5] }).rect, null);
  assert.equal(read({ rect: [1, 2, 3, 'x'] }).rect, null);
  assert.equal(read({ rect: [1, 2, 3, NaN] }).rect, null);
  assert.equal(read({ rect: [1, 2, 3, Infinity] }).rect, null);
  assert.equal(read({ rect: 'abcd' }).rect, null);
  assert.deepEqual(plain(read({ rect: [-1e12, 0, 1e12, 5] }).rect), [-1e6, 0, 1e6, 5], 'a number is held to a sane size');
});

test('the page the frame shows is a path below the file that was opened, or nothing', () => {
  const entry = 'http://localhost:8768/api/transcript-reader/html/KEY/plan.html';
  const at = (p) => page.relative(entry, p);
  assert.equal(at('/api/transcript-reader/html/KEY/plan.html'), '', 'the file itself');
  assert.equal(at('/api/transcript-reader/html/KEY/second.html'), 'second.html', 'a link to another page beside it');
  assert.equal(at('/api/transcript-reader/html/KEY/sub/third%20page.html'), 'sub/third page.html', 'below it, decoded');
  assert.equal(at('/api/transcript-reader/html/OTHER/plan.html'), '', 'another key is not a page of this file');
  assert.equal(at('/api/transcript-reader/html/KEY/'), '');
  assert.equal(at('/api/transcript-reader/html/KEY/../etc/passwd'), '', 'dot segments');
  assert.equal(at('/api/transcript-reader/html/KEY/a/./b.html'), '');
  assert.equal(at('/api/transcript-reader/html/KEY/a%2Fb.html'), '', 'an encoded slash is no folder');
  assert.equal(at('/api/transcript-reader/html/KEY/a%5Cb.html'), '', 'nor a backslash');
  assert.equal(at('/api/transcript-reader/html/KEY/%00.html'), '');
  assert.equal(at('/api/transcript-reader/html/KEY/%ZZ.html'), '', 'a bad escape');
  assert.equal(at('/api/transcript-reader/html/KEY//x.html'), '', 'an empty segment');
  assert.equal(at('/api/transcript-reader/html/KEY/' + 'a'.repeat(400) + '.html'), '', 'too long');
  assert.equal(at(7), '');
  assert.equal(at(undefined), '');
  assert.equal(page.relative(undefined, '/x/y.html'), '');
  // the hosted copy's worker answers at view/<key>/<name>
  assert.equal(page.relative('https://laptop.example/setup/transcript-reader/out/hosted/view/KEY/plan.html', '/setup/transcript-reader/out/hosted/view/KEY/plan.html'), '');
});

test('"Comment on this" goes under the end of the selection, scaled and moved with the frame, and inside the frame', () => {
  const frameBox = { left: 100, top: 200, width: 800, height: 600 };
  const base = { frame: frameBox, layout: { width: 800, height: 600 }, button: { width: 120, height: 28 }, view: { width: 1440, scrollX: 0, scrollY: 0 } };
  const at = (rect, extra = {}) => plain(page.place({ ...base, rect, ...extra }));
  // Under the selection, left edge with the words, 6 px below.
  assert.deepEqual(at([50, 100, 250, 120]), { left: 150, top: 326 });
  // The page is scrolled: the button is placed in page coordinates (it is absolute in the page).
  assert.deepEqual(at([50, 100, 250, 120], { view: { width: 1440, scrollX: 0, scrollY: 300 } }), { left: 150, top: 626 });
  // A frame laid out 1280 wide and shown at 800: the words are where they are on screen.
  assert.deepEqual(at([100, 200, 300, 230], { layout: { width: 1280, height: 960 } }), { left: 100 + 62.5, top: 200 + 230 * 0.625 + 6 });
  // No room under it inside the frame: above its first line instead.
  assert.deepEqual(at([50, 560, 250, 590]), { left: 150, top: 200 + 560 - 6 - 28 });
  // A selection taller than the frame: along the frame's bottom edge.
  assert.deepEqual(at([50, 10, 250, 900]), { left: 150, top: 200 + 600 - 28 - 6 });
  // Never off the right of the window, never left of 8 px.
  assert.equal(at([790, 100, 799, 120]).left, 890);
  assert.equal(at([700, 100, 790, 120], { view: { width: 900, scrollX: 0, scrollY: 0 } }).left, 900 - 120 - 8);
  // Scrolled out of the frame, above or below: nothing to point at.
  assert.deepEqual(at([50, -80, 250, -10]), { hidden: true });
  assert.deepEqual(at([50, 700, 250, 720]), { hidden: true });
  assert.deepEqual(at([900, 100, 950, 120]), { hidden: true });
  // A frame that has no layout size yet is taken at its own scale.
  assert.equal(at([50, 100, 250, 120], { layout: { width: 0, height: 0 } }).left, 150);
});
