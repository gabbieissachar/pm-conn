'use strict';

// Tests for "Copy path" in the Documents view (prototype/template.html: pathCopy, paintPathCopy, copyPathNow, copyPathButton). Run from the repo root:
//   node --test setup/transcript-reader/copypath.test.js
// The page's own code runs here on stand-ins for the buttons, the clipboard and the timers; the buttons in a real browser (a click, the words, the clock, light and
// dark, a phone) are e2e/doc-copy-path-check.js. The paths below are invented.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const page = fs.readFileSync(path.join(__dirname, 'prototype', 'template.html'), 'utf8');
const source = page.slice(page.indexOf('  const PATH_COPY_MS'), page.indexOf('  async function copyDock()'));

// A button as the page makes it: words, a tooltip, data attributes, the label a screen reader reads, and the click handler it was given.
function fakeButton({ icon = false } = {}) {
  const b = {
    dataset: {}, attrs: {}, title: '', textContent: '', handlers: {}, icon,
    classList: { contains: (name) => icon && name === 'view-btn' },
    setAttribute(k, v) { this.attrs[k] = v; },
    addEventListener(type, handler) { this.handlers[type] = handler; },
  };
  return b;
}

function world({ copied = true } = {}) {
  const buttons = [];
  const timers = [];
  const copies = [];
  const live = { textContent: '' };
  const sandbox = {
    $: () => { const b = fakeButton(); buttons.push(b); return b; },
    document: { querySelectorAll: (selector) => { assert.equal(selector, '[data-copy-path]'); return buttons.filter((b) => b.dataset.copyPath !== undefined); } },
    copyText: async (text) => { copies.push(text); return typeof copied === 'function' ? copied() : copied; },
    copyLive: live,
    setTimeout: (fn, ms) => { timers.push({ fn, ms, cleared: false }); return timers.length; },
    clearTimeout: (id) => { if (id && timers[id - 1]) timers[id - 1].cleared = true; },
    Object,
  };
  const api = vm.runInNewContext(source + '\n({ pathCopy, paintPathCopy, copyPathNow, copyPathButton, PATH_COPY_MS })', sandbox);
  const live_ = () => timers.filter((t) => !t.cleared);
  return { api, buttons, timers, copies, live, pending: live_ };
}
const flush = () => new Promise((resolve) => setImmediate(resolve));

test('a button is made for a file with a path, carries that path and says what it copies; a file with no path has none', () => {
  const w = world();
  assert.equal(w.api.copyPathButton({ name: 'notes.md', dir: '~/work' }), null, 'the shortened folder is not a path to give');
  const b = w.api.copyPathButton({ name: 'notes.md', dir: '~/work', path: '/Users/someone/work/notes.md' });
  assert.equal(b.dataset.copyPath, '/Users/someone/work/notes.md');
  assert.equal(b.textContent, 'Copy path');
  assert.equal(b.title, 'Copy the full path to the clipboard: /Users/someone/work/notes.md');
  assert.equal(b.dataset.phase, undefined);
});

test('a click copies the full path, exactly, and the buttons say Copied, tell a screen reader once and go back after a moment', async () => {
  const w = world();
  const b = w.api.copyPathButton({ path: '/Users/someone/work/notes.md' });
  b.handlers.click();
  await flush();
  assert.deepEqual(w.copies, ['/Users/someone/work/notes.md'], 'nothing but the path goes to the clipboard');
  assert.equal(b.textContent, 'Copied');
  assert.equal(b.dataset.phase, 'copied');
  assert.equal(w.live.textContent, '', 'the announcement is cleared first so the same words are said again');
  const announce = w.timers.find((t) => t.ms === 30);
  announce.fn();
  assert.equal(w.live.textContent, 'Path copied');
  const back = w.pending().find((t) => t.ms === w.api.PATH_COPY_MS);
  assert.equal(w.api.PATH_COPY_MS, 1500);
  back.fn();
  assert.equal(b.textContent, 'Copy path');
  assert.equal(b.dataset.phase, undefined);
});

test('a clipboard that refuses says Copy failed, and says it to a screen reader', async () => {
  const w = world({ copied: false });
  const b = w.api.copyPathButton({ path: '/Users/someone/work/notes.md' });
  b.handlers.click();
  await flush();
  assert.equal(b.textContent, 'Copy failed');
  assert.equal(b.dataset.phase, 'failed');
  w.timers.find((t) => t.ms === 30).fn();
  assert.equal(w.live.textContent, 'Copy failed');
  w.pending().find((t) => t.ms === 1500).fn();
  assert.equal(b.textContent, 'Copy path');
});

test('the text button and the folded header\'s icon say the same, each in its own way, and only for the file that was copied', async () => {
  const w = world();
  const text = w.api.copyPathButton({ path: '/Users/someone/work/notes.md' });
  const icon = fakeButton({ icon: true });
  icon.dataset.copyPath = '/Users/someone/work/notes.md';
  const other = fakeButton({ icon: true });
  other.dataset.copyPath = '/Users/someone/work/other.md';
  w.buttons.push(icon, other);
  w.api.paintPathCopy(icon);
  assert.equal(icon.title, 'Copy the full path to the clipboard: /Users/someone/work/notes.md');
  text.handlers.click();
  await flush();
  assert.equal(icon.title, 'Copied', 'the icon\'s tooltip says what it did');
  assert.equal(icon.attrs['aria-label'], undefined, 'its name is the markup\'s and stays Copy path: the answer is said once, by the live region, not again by a name that changes under a focused button');
  assert.equal(icon.dataset.phase, 'copied', 'the page colours it by the phase');
  assert.equal(icon.textContent, '', 'an icon has no words in it');
  assert.equal(other.dataset.phase, undefined, 'a button for another file is not told');
  assert.equal(other.title, 'Copy the full path to the clipboard: /Users/someone/work/other.md', 'it keeps its own tooltip');
  w.pending().find((t) => t.ms === 1500).fn();
  assert.equal(icon.title, 'Copy the full path to the clipboard: /Users/someone/work/notes.md');
  assert.equal(icon.dataset.phase, undefined);
});

test('two copies close together are announced once: the first announcement is stopped when the second begins', async () => {
  const w = world();
  const a = w.api.copyPathButton({ path: '/Users/someone/work/a.md' });
  a.handlers.click();
  await flush();
  const first = w.timers.filter((t) => t.ms === 30)[0];
  a.handlers.click();
  await flush();
  assert.equal(first.cleared, true, 'the 30 ms wait of the first is cancelled');
  assert.equal(w.timers.filter((t) => t.ms === 30 && !t.cleared).length, 1);
});

test('a header drawn again while it says Copied says it too (every build draws the header again), and not for another file', async () => {
  const w = world();
  w.api.copyPathButton({ path: '/Users/someone/work/notes.md' }).handlers.click();
  await flush();
  const again = w.api.copyPathButton({ path: '/Users/someone/work/notes.md' });
  assert.equal(again.textContent, 'Copied');
  assert.equal(again.dataset.phase, 'copied');
  const elsewhere = w.api.copyPathButton({ path: '/Users/someone/work/other.md' });
  assert.equal(elsewhere.textContent, 'Copy path');
});

test('a second copy before the first has gone back replaces it: one clock runs, and it is the second\'s', async () => {
  const w = world();
  const a = w.api.copyPathButton({ path: '/Users/someone/work/a.md' });
  const b = w.api.copyPathButton({ path: '/Users/someone/work/b.md' });
  a.handlers.click();
  await flush();
  b.handlers.click();
  await flush();
  assert.equal(w.pending().filter((t) => t.ms === 1500).length, 1, 'the first one\'s clock was stopped');
  assert.equal(b.textContent, 'Copied');
  assert.equal(a.textContent, 'Copy path', 'the first file is not said to be on the clipboard any more');
});

test('the page wires the icon to the same routine and shows it for the file on screen (the markup and the two places that draw it)', () => {
  assert.match(page, /<button class="view-btn" id="copypath-quick" type="button" aria-label="Copy path" title="Copy path" hidden>/, 'the icon is in the folded header, hidden until a file is open');
  assert.match(page, /document\.getElementById\("copypath-quick"\)\.addEventListener\("click", event => \{ const path = event\.currentTarget\.dataset\.copyPath; if \(path\) copyPathNow\(path\); \}\);/);
  assert.match(page, /const copyPath = copyPathButton\(d\);/, 'the header draws the text button for every kind of file');
  assert.match(page, /\.\.\.\(copyPath \? \[copyPath\] : \[\]\)\);  \/\/ a file no turn named/, 'in the controls');
  assert.match(page, /both\(edit, "Open in editor", "Editor"\)\] : \[\]\), \.\.\.\(copyPath \? \[copyPath\] : \[\]\)\);/, 'and in the expanded view\'s own header');
});

// The older way of copying (no clipboard API: a page on a plain http address) selects a textarea of its own; it gives the focus and the selection back.
function olderWay({ execOk = true } = {}) {
  const text = page.slice(page.indexOf('  async function copyText('), page.indexOf('  // "Copy path" in the Documents view'));
  const log = [];
  const body = { tagName: 'BODY' };
  const button = { tagName: 'BUTTON', focus: (options) => log.push(['focus', options]) };
  const ranges = ['range-one', 'range-two'];
  const selection = {
    rangeCount: ranges.length,
    getRangeAt: (i) => ranges[i],
    removeAllRanges: () => log.push(['removeAllRanges']),
    addRange: (range) => log.push(['addRange', range]),
  };
  const textarea = { value: '', select: () => log.push(['select']), remove: () => log.push(['remove']) };
  const doc = {
    body: { ...body, append: (node) => log.push(['append', node === textarea]) },
    activeElement: button,
    execCommand: (cmd) => { log.push(['exec', cmd, textarea.value]); return execOk; },
  };
  const sandbox = { navigator: {}, document: doc, window: { getSelection: () => selection }, $: () => textarea, Array, Promise };
  const copyText = vm.runInNewContext(text + '\ncopyText', sandbox);
  return { copyText, log, doc, button };
}

test('the older way copies the text, and gives back the focus and the selected words (a keyboard user stays on the button)', async () => {
  const w = olderWay();
  assert.equal(await w.copyText('/Users/someone/work/notes.md'), true);
  const steps = w.log.map((entry) => entry[0]);
  assert.deepEqual(steps, ['append', 'select', 'exec', 'remove', 'removeAllRanges', 'addRange', 'addRange', 'focus']);
  assert.deepEqual(w.log.find((entry) => entry[0] === 'exec'), ['exec', 'copy', '/Users/someone/work/notes.md'], 'the textarea held the path when copy ran');
  assert.deepEqual(w.log.filter((entry) => entry[0] === 'addRange').map((entry) => entry[1]), ['range-one', 'range-two'], 'every range that was selected is selected again');
  assert.equal(w.log.find((entry) => entry[0] === 'focus')[1].preventScroll, true, 'the page does not scroll to the button');
});

test('the older way says no when copy is refused, and still gives the focus back', async () => {
  const w = olderWay({ execOk: false });
  assert.equal(await w.copyText('x'), false);
  assert.ok(w.log.some((entry) => entry[0] === 'focus'));
});

test('the older way has nothing to give back when nothing was focused: it does not focus the page itself', async () => {
  const w = olderWay();
  w.doc.activeElement = w.doc.body;
  assert.equal(await w.copyText('x'), true);
  assert.equal(w.log.some((entry) => entry[0] === 'focus'), false);
});
