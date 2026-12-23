'use strict';

// Tests for the page's side of the pinned folders and the search box of Files > Folder (prototype/template.html: the block that starts at `const folderPins` and the box made in `docShell`). The page's own
// code runs here in a sandbox on stand-ins for the server calls, the timers and the rest of the page; the folder in a real browser is e2e/doc-folder-find-check.js, and the rules (what a row is, what
// the count says) are docfiles.test.js's. Run from the repo root:
//   node --test setup/transcript-reader/folderfindpage.test.js

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const page = fs.readFileSync(path.join(__dirname, 'prototype', 'template.html'), 'utf8');
const docfilesSource = fs.readFileSync(path.join(__dirname, 'prototype', 'docfiles.js'), 'utf8');
// The block: the pinned folders' state and calls, the search's, and what a result or a pin does when it is chosen (up to the helper that redraws the slots).
const block = (() => {
  const at = page.indexOf('  const folderPins = {');
  const end = page.indexOf('  // The slots of the folder way are drawn again with every build', at);
  assert.ok(at > 0 && end > at, 'the block is in the page');
  return page.slice(at, end);
})();

function world({ listing = { path: '/Users/x/work/plan', name: 'plan' }, stored = null } = {}) {
  const calls = [];
  const timers = [];
  const pending = { list: [], change: [], find: [] };
  const defer = (kind, ...args) => new Promise((resolve, reject) => { pending[kind].push({ args, resolve, reject }); });
  const input = { value: '' };
  const sandbox = {
    calls, timers, pending, input,
    docfiles: vm.runInNewContext(docfilesSource + '\ndocfiles', { String, Map, Set, Math }),
    docView: { folder: true, path: listing ? listing.path : '/Users/x/work/plan', listing },
    docList: { shell: { find: { input } } },
    browseOn: () => true,
    paintFiles: () => { calls.push(['paint']); },
    browseTo: (p) => { calls.push(['browseTo', p]); },
    browseOpen: (row) => { calls.push(['browseOpen', row.path]); },
    appendMarked: () => {},
    localStorage: { getItem: () => stored, setItem: (k, v) => { calls.push(['store', k, v]); sandbox.stored = v; } },
    live: {
      folderPinsList: () => defer('list'),
      folderPinsChange: (change) => defer('change', change),
      dirFind: (folder, q, signal) => defer('find', folder, q, signal),
    },
    setTimeout: (fn, ms) => { timers.push({ fn, ms, live: true }); return timers.length; },
    clearTimeout: (id) => { if (timers[id - 1]) timers[id - 1].live = false; },
    AbortController, Number, String, Boolean, Object, Array, Promise, Error,
  };
  const api = vm.runInNewContext(block + '\n({ folderPins, docFind, pinsLoad, pinsChange, pinsStamp, pinsFold, findAgain, findRun, findReset, findTyped, foundOpen, pinOpen, searchFolder })', sandbox);
  return { ...api, sandbox, calls, timers, pending, input };
}
const settle = async () => { for (let i = 0; i < 8; i += 1) await new Promise((resolve) => setImmediate(resolve)); };
const pins = (...names) => names.map((n) => ({ path: '/p/' + n, name: n, shown: '~/p/' + n, pinned: 1, state: 'ok' }));
const paints = (w) => w.calls.filter((c) => c[0] === 'paint').length;

test('pins: they are read from the server when asked, and the page draws them when they come', async () => {
  const w = world();
  assert.equal(w.folderPins.loaded, false);
  w.pinsLoad();
  assert.equal(w.folderPins.loading, true);
  assert.equal(w.pending.list.length, 1);
  w.pending.list[0].resolve({ rev: 4, pins: pins('a', 'b') });
  await settle();
  assert.deepEqual([w.folderPins.loaded, w.folderPins.loading, w.folderPins.rev, w.folderPins.pins.map((p) => p.name), w.folderPins.error], [true, false, 4, ['a', 'b'], '']);
  assert.ok(paints(w) >= 1, 'and the panel is drawn again');
});

test('pins: a list that could not be read says so with the server\'s words, and the page keeps what it had', async () => {
  const w = world();
  w.pinsLoad();
  w.pending.list[0].resolve({ rev: 1, pins: pins('a') });
  await settle();
  w.pinsLoad();
  w.pending.list[1].reject(Object.assign(new Error('Signed out: reload the page to sign in again.'), { status: 401 }));
  await settle();
  assert.equal(w.folderPins.error, 'Signed out: reload the page to sign in again.');
  assert.deepEqual(w.folderPins.pins.map((p) => p.name), ['a'], 'the pins it had stay');
  assert.equal(w.folderPins.loading, false);
  w.pinsLoad();
  assert.equal(w.folderPins.error, '', 'asking again clears it');
  const plain = world();
  plain.pinsLoad();
  plain.pending.list[0].reject({});
  await settle();
  assert.equal(plain.folderPins.error, 'The pinned folders could not be read.', 'an error with no words has the page\'s own');
});

test('pins: a read that a newer read or a change overtook is dropped, whatever order the answers come in', async () => {
  const w = world();
  w.pinsLoad(); w.pinsLoad();
  w.pending.list[1].resolve({ rev: 2, pins: pins('new') });
  await settle();
  w.pending.list[0].resolve({ rev: 1, pins: pins('old') });
  await settle();
  assert.deepEqual(w.folderPins.pins.map((p) => p.name), ['new'], 'the first read answered last and is not what the page shows');
  w.pinsLoad();
  w.pinsChange({ op: 'add', path: '/p/c' });
  w.pending.list[2].resolve({ rev: 2, pins: pins('new') });
  await settle();
  assert.deepEqual(w.folderPins.pins.map((p) => p.name), ['new']);
  w.pending.change[0].resolve({ rev: 3, pins: pins('new', 'c') });
  await settle();
  assert.deepEqual(w.folderPins.pins.map((p) => p.name), ['new', 'c'], 'the change\'s answer is the list');
  assert.equal(w.folderPins.rev, 3);
});

test('pins: a change is one at a time (a second tap while one is on its way does nothing), and its answer replaces the list', async () => {
  const w = world();
  w.pinsChange({ op: 'add', path: '/p/a' });
  assert.equal(w.folderPins.busy, true);
  w.pinsChange({ op: 'add', path: '/p/b' });
  assert.equal(w.pending.change.length, 1, 'one request');
  assert.deepEqual(w.pending.change[0].args, [{ op: 'add', path: '/p/a' }]);
  w.pending.change[0].resolve({ rev: 1, pins: pins('a') });
  await settle();
  assert.deepEqual([w.folderPins.busy, w.folderPins.pins.map((p) => p.name), w.folderPins.loaded], [false, ['a'], true]);
  w.pinsChange({ op: 'remove', path: '/p/a' });
  assert.equal(w.pending.change.length, 2, 'and the next one goes');
});

test('pins: a change the server refused says why, and the list stays as it was', async () => {
  const w = world();
  w.pinsChange({ op: 'add', path: '/p/a' });
  w.pending.change[0].resolve({ rev: 1, pins: pins('a') });
  await settle();
  w.pinsChange({ op: 'add', path: '/p/z' });
  w.pending.change[1].reject(Object.assign(new Error('20 folders are pinned already: unpin one first.'), { status: 409, code: 'too_many' }));
  await settle();
  assert.equal(w.folderPins.error, '20 folders are pinned already: unpin one first.');
  assert.deepEqual(w.folderPins.pins.map((p) => p.name), ['a']);
  assert.equal(w.folderPins.busy, false, 'and the buttons work again');
  const bare = world();
  bare.pinsChange({ op: 'add', path: '/p/a' });
  bare.pending.change[0].reject({});
  await settle();
  assert.equal(bare.folderPins.error, 'The pin could not be changed.');
});

test('pins: the server\'s count of changes (with every poll) brings in a change made elsewhere, once, and only for a page that has read the list and is not changing it', async () => {
  const w = world();
  w.pinsStamp(3);
  assert.equal(w.pending.list.length, 0, 'a list never read is read when Folder is shown, not by the poll');
  w.pinsLoad();
  w.pending.list[0].resolve({ rev: 3, pins: pins('a') });
  await settle();
  w.pinsStamp(3); w.pinsStamp(undefined); w.pinsStamp(null); w.pinsStamp('x');
  assert.equal(w.pending.list.length, 1, 'the same count, or none, asks for nothing');
  w.pinsStamp(4);
  assert.equal(w.pending.list.length, 2, 'a different count asks for the list');
  w.pending.list[1].resolve({ rev: 4, pins: pins('a', 'b') });
  await settle();
  w.pinsStamp(4);
  assert.equal(w.pending.list.length, 2, 'and once it has it, it asks no more');
  w.pinsChange({ op: 'add', path: '/p/c' });
  w.pinsStamp(5);
  assert.equal(w.pending.list.length, 2, 'while this page changes the list, the poll does not read it (its own answer is the list)');
});

test('pins: the group folds and unfolds, and the owner\'s choice is kept in this browser', () => {
  const w = world();
  assert.equal(w.folderPins.open, true, 'open to begin with');
  w.pinsFold();
  assert.equal(w.folderPins.open, false);
  assert.deepEqual(w.calls.find((c) => c[0] === 'store'), ['store', 'tr-folderpins', '0']);
  w.pinsFold();
  assert.equal(w.folderPins.open, true);
  assert.deepEqual(w.calls.filter((c) => c[0] === 'store').pop(), ['store', 'tr-folderpins', '1']);
  assert.equal(world({ stored: '0' }).folderPins.open, false, 'and it starts as it was left');
  assert.equal(world({ stored: '1' }).folderPins.open, true);
  assert.equal(world({ stored: 'rubbish' }).folderPins.open, true);
});

test('search: nothing typed asks nothing; words typed ask once the typing pauses, in the folder on screen, and the answer is drawn', async () => {
  const w = world();
  w.docFind.q = '   ';
  w.findAgain(250);
  assert.equal(w.timers.length, 0);
  assert.deepEqual([w.docFind.loading, w.docFind.answer], [false, null]);
  w.docFind.q = ' engine ';
  w.findAgain(250);
  assert.equal(w.timers.length, 1);
  assert.equal(w.timers[0].ms, 250, 'a pause after the last key');
  assert.equal(w.pending.find.length, 0, 'nothing is asked while the keys are still coming');
  w.timers[0].fn();
  assert.equal(w.pending.find.length, 1);
  assert.deepEqual(w.pending.find[0].args.slice(0, 2), ['/Users/x/work/plan', 'engine'], 'the folder on screen, the words trimmed');
  assert.equal(w.pending.find[0].args[2].aborted, false, 'with a signal to give the request up by');
  assert.equal(w.docFind.loading, true);
  const answer = { path: '/Users/x/work/plan', q: 'engine', results: [{ name: 'engines', kind: 'dir', path: '/Users/x/work/plan/engines', where: '' }], truncated: false, partial: false };
  w.pending.find[0].resolve(answer);
  await settle();
  assert.deepEqual([w.docFind.loading, w.docFind.answer === answer, w.docFind.error], [false, true, '']);
  assert.ok(paints(w) >= 1);
});

test('search: more typed before the answer comes gives up the old request and drops its answer, and an answer for words no longer in the box is never drawn', async () => {
  const w = world();
  w.docFind.q = 'eng'; w.findAgain(0); w.timers[0].fn();
  const first = w.pending.find[0];
  assert.equal(first.args[2].aborted, false);
  w.docFind.q = 'engin'; w.findAgain(0);
  assert.equal(first.args[2].aborted, true, 'the request for "eng" is given up (the server stops its walk)');
  w.timers[1].fn();
  const second = w.pending.find[1];
  second.resolve({ path: '/Users/x/work/plan', results: [{ name: 'engines', kind: 'dir', path: '/x/engines', where: '' }] });
  await settle();
  first.resolve({ path: '/Users/x/work/plan', results: [{ name: 'eng-old', kind: 'dir', path: '/x/eng-old', where: '' }] });
  await settle();
  assert.deepEqual(w.docFind.answer.results.map((r) => r.name), ['engines'], 'the older request answered last and is dropped');
  const aborted = world();
  aborted.docFind.q = 'eng'; aborted.findAgain(0); aborted.timers[0].fn();
  const old = aborted.pending.find[0];
  aborted.docFind.q = 'engi'; aborted.findAgain(0);
  old.reject(Object.assign(new Error('The operation was aborted.'), { name: 'AbortError' }));
  await settle();
  assert.equal(aborted.docFind.error, '', 'a request the page gave up is not an error to show');
});

test('search: a word typed and then deleted before the pause asks nothing, and the box emptied clears the answer and gives up what is on its way', async () => {
  const w = world();
  w.docFind.q = 'eng'; w.findAgain(250);
  w.docFind.q = ''; w.findAgain(250);
  assert.equal(w.timers[0].live, false, 'the pause that was waiting is cancelled');
  assert.equal(w.timers.length, 1, 'and no other is started');
  assert.equal(w.pending.find.length, 0);
  w.docFind.q = 'eng'; w.findAgain(0); w.timers[1].fn();
  w.pending.find[0].resolve({ path: '/Users/x/work/plan', results: [] });
  await settle();
  assert.notEqual(w.docFind.answer, null);
  w.docFind.q = 'engi'; w.findAgain(0); w.timers[2].fn();
  const inflight = w.pending.find[1];
  w.input.value = 'engi';
  w.findReset();
  assert.deepEqual([w.docFind.q, w.docFind.answer, w.docFind.loading, w.docFind.error, w.input.value], ['', null, false, '', ''], 'Esc, the x, a folder chosen: nothing is left of the search, the box included');
  assert.equal(inflight.args[2].aborted, true);
  inflight.resolve({ path: '/Users/x/work/plan', results: [{ name: 'late', kind: 'dir', path: '/x/late', where: '' }] });
  await settle();
  assert.equal(w.docFind.answer, null, 'an answer that comes after the reset is dropped');
});

test('search: an answer the server refused is shown in its words, and what the server would refuse is not asked', async () => {
  const w = world();
  w.docFind.q = 'engine'; w.findAgain(0); w.timers[0].fn();
  w.pending.find[0].reject(Object.assign(new Error('Searches are already running. Try again in a moment.'), { status: 429, code: 'busy' }));
  await settle();
  assert.equal(w.docFind.error, 'Searches are already running. Try again in a moment.');
  assert.equal(w.docFind.answer, null);
  assert.equal(w.docFind.loading, false);
  w.docFind.q = 'engine'; w.findAgain(0);
  assert.equal(w.docFind.error, '', 'a new search starts clean');
  const bare = world();
  bare.docFind.q = 'engine'; bare.findAgain(0); bare.timers[0].fn();
  bare.pending.find[0].reject({});
  await settle();
  assert.equal(bare.docFind.error, 'The search did not finish.');
  const many = world();
  many.docFind.q = 'a b c d e f'; many.findAgain(0);
  assert.equal(many.timers.length, 0, 'six words: the page says so itself and does not ask');
  assert.equal(many.docFind.loading, false);
  many.findRun();
  assert.equal(many.pending.find.length, 0);
  const nowhere = world({ listing: null });
  nowhere.sandbox.docView.path = '';
  nowhere.docFind.q = 'engine'; nowhere.findRun();
  assert.equal(nowhere.pending.find.length, 0, 'no folder on screen, nothing to search');
});

test('search: the folder searched is the one the listing says (its real path), else the one being read', () => {
  assert.equal(world().searchFolder(), '/Users/x/work/plan');
  const loading = world({ listing: null });
  loading.sandbox.docView.path = '/Users/x/work/other';
  assert.equal(loading.searchFolder(), '/Users/x/work/other');
});

test('search: a folder chosen from the matches is gone into and the search is over; a file is opened with the folder it is in on screen; a pin is gone into the same way', () => {
  const w = world();
  w.docFind.q = 'engine'; w.input.value = 'engine';
  w.foundOpen({ dir: true, path: '/Users/x/work/plan/engines', parent: '/Users/x/work/plan' });
  assert.deepEqual(w.calls.filter((c) => c[0] === 'browseTo'), [['browseTo', '/Users/x/work/plan/engines']]);
  assert.deepEqual([w.docFind.q, w.input.value], ['', ''], 'the box is empty before the folder is read');
  const file = world();
  file.docFind.q = 'inner'; file.input.value = 'inner';
  file.sandbox.docView.listing = { path: '/Users/x/work/plan' };
  file.foundOpen({ dir: false, path: '/Users/x/work/plan/sub-a/inner.md', parent: '/Users/x/work/plan/sub-a' });
  assert.deepEqual(file.calls.filter((c) => c[0] === 'browseOpen'), [['browseOpen', '/Users/x/work/plan/sub-a/inner.md']]);
  assert.equal(file.sandbox.docView.path, '/Users/x/work/plan/sub-a', 'the file\'s own folder is the one shown');
  assert.equal(file.sandbox.docView.listing, null, 'and it is read for the file');
  assert.equal(file.sandbox.docView.back, '/Users/x/work/plan', 'with the way back to where the search was');
  assert.equal(file.docFind.q, '');
  assert.equal(file.calls.filter((c) => c[0] === 'browseTo').length, 0);
  const pin = world();
  pin.docFind.q = 'engine'; pin.input.value = 'engine';
  pin.pinOpen({ path: '/p/engines' });
  assert.deepEqual(pin.calls.filter((c) => c[0] === 'browseTo'), [['browseTo', '/p/engines']]);
  assert.deepEqual([pin.docFind.q, pin.input.value], ['', '']);
});

test('search: typing draws the panel at once (the box is the page\'s, not drawn again) and asks the server after the pause', () => {
  const w = world();
  w.input.value = 'eng';
  w.findTyped({ find: { input: w.input } });
  assert.equal(w.docFind.q, 'eng');
  assert.equal(w.timers.length, 1);
  assert.equal(w.timers[0].ms, 250);
  assert.ok(paints(w) >= 1);
});

test('the page keeps the search box out of the parts it draws again, hooks the pins to the poll, and clears the search with the folder', () => {
  const shell = page.slice(page.indexOf('  function docShell() {'), page.indexOf('  // The expanded view\'s layout'));
  assert.match(shell, /browse\.append\(bhead, fnode, bpins, bbody\);/, 'the box sits between slots; the slots are what is drawn again');
  assert.match(shell, /finput\.addEventListener\("input", \(\) => findTyped\(shell\)\);/);
  assert.match(shell, /e\.key === "Escape" && finput\.value/, 'Esc empties the box');
  assert.match(shell, /e\.key === "Enter"/, 'and Enter opens the first match');
  const paint = page.slice(page.indexOf('  function paintBrowse(shell) {'), page.indexOf('  function docShell() {'));
  assert.doesNotMatch(paint, /shell\.browse\.replaceChildren/, 'the whole panel is never replaced: the box would lose what is typed and the focus');
  assert.match(paint, /redraw\(shell\.bhead, head\);\s*redraw\(shell\.bpins, [^\n]*\);\s*redraw\(shell\.bbody, \.\.\.body\);/);
  assert.match(paint, /docView\.path = there; docView\.listing = null; findReset\(\); browseLoad\(there\);/, 'a file opened from elsewhere brings its own folder and ends the search');
  assert.match(page, /pinsStamp\(s\.stamps && s\.stamps\.folderpins\);/, 'every poll tells the page the count of changes to the pins');
  assert.match(page, /docView\.forDoc = null; docView\.path = ""; docView\.listing = null; docView\.error = "";\s*docView\.ask \+= 1; docView\.loading = false;[^\n]*\n\s*findReset\(\);\s*if \(folder\) pinsLoad\(\);/, 'Groups or Folder starts the search over, and Folder reads the pins');
  assert.match(page, /if \(docfiles\.findInput\(docFind\.q\)\.run\) findAgain\(0\);/, 'going to another folder with words typed (the way up from no match) searches that folder');
});
