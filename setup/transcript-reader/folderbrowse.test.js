'use strict';

// Tests for the page's side of browsing a folder (prototype/template.html: `chosenAgain`, the folder state). Run from the repo root:
//   node --test setup/transcript-reader/folderbrowse.test.js
// The page's own code runs here on stand-ins for the server calls; the folder in a real browser is e2e/doc-folder-check.js.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const page = fs.readFileSync(path.join(__dirname, 'prototype', 'template.html'), 'utf8');
const chosenAgain = (() => {
  const at = page.indexOf('  async function chosenAgain(d, ask)');
  return page.slice(at, page.indexOf('\n  }\n', at) + 4);
})();

function world({ known = true } = {}) {
  const calls = [];
  const sandbox = {
    browsedDocs: new Map(known ? [['a1b2c3d4e5', { rec: {}, sid: 's' }]] : []),
    live: { dirOpen: async (p, machine) => { calls.push(['dirOpen', p, machine]); return {}; } },
    machines: { docMachine: (d) => (d && d.machine) || null },   // a file of this machine: nothing names another
  };
  const run = vm.runInNewContext(chosenAgain + '\nchosenAgain', sandbox);
  return { run, calls };
}
const notListed = () => Object.assign(new Error('That file is not on the page. Sync to rebuild it.'), { code: 'not_listed', status: 404 });

test('a file opened from a folder whose choice the server forgot (a restart) is chosen again and opened once more', async () => {
  const w = world();
  const results = [];
  const ask = async () => { results.push('ask'); if (results.length === 1) throw notListed(); return { text: 'the file' }; };
  const out = await w.run({ id: 'a1b2c3d4e5', path: '/Users/someone/notes/x.md' }, ask);
  assert.equal(out.text, 'the file');
  assert.deepEqual(results, ['ask', 'ask']);
  assert.deepEqual(w.calls, [['dirOpen', '/Users/someone/notes/x.md', null]]);
});

test('a file the build lists, or any other trouble, is not chosen again: the error is the person\'s to read', async () => {
  const w = world({ known: false });
  await assert.rejects(w.run({ id: 'a1b2c3d4e5', path: '/x.md' }, async () => { throw notListed(); }), /not on the page/);
  assert.deepEqual(w.calls, [], 'an id the page never opened from a folder is not registered by the page');
  const k = world();
  await assert.rejects(k.run({ id: 'a1b2c3d4e5', path: '/x.md' }, async () => { throw Object.assign(new Error('That file is gone.'), { code: 'gone' }); }), /gone/);
  assert.deepEqual(k.calls, []);
  const second = world();
  let tries = 0;
  await assert.rejects(second.run({ id: 'a1b2c3d4e5', path: '/x.md' }, async () => { tries += 1; throw notListed(); }), /not on the page/);
  assert.equal(tries, 2, 'chosen again once, and then the answer stands');
  assert.equal(second.calls.length, 1);
});

test('the page keeps the way a folder was reached, and every pending read is dropped when Groups or Folder changes', () => {
  assert.match(page, /docView\.back = docView\.listing \? docView\.listing\.path : docView\.back;/, 'browseTo remembers where the person came from');
  assert.match(page, /docView\.ask \+= 1; docView\.loading = false;/, 'a read still on its way is for a folder nobody is looking at');
  assert.match(page, /label: "Back to " \+/, 'a folder that fails offers the way back');
});

test('a file with no time of change is listed without one: its size in the folder, how it got there in the file list', () => {
  const line = (name) => new RegExp(`\n  const ${name} = [^\n]+`).exec(page)[0];
  const fn = (name) => { const at = page.indexOf(`  function ${name}(`); return page.slice(at, page.indexOf('\n  }\n', at) + 4); };
  const element = (tag, cls, text) => ({ textContent: text || '', dataset: {}, children: [], append(...c) { this.children.push(...c); }, setAttribute() {}, addEventListener() {} });
  const { browseRow, fileRow } = vm.runInNewContext(`${['fmtTime', 'fmtShortDay', 'fmtSize', 'fmtListed'].map(line).join('')}\n${fn('browseRow')}${fn('fileRow')}\n({ browseRow, fileRow })`, {
    $: element, DOC_ICON: {}, state: {}, data: { documents: { d1: { name: 'a.md', dir: '~/x' } } }, docfiles: { iconKind: () => 'md' }, appendMarked: (node) => node,
  });
  const file = { name: 'a.md', path: '/x/a.md', kind: 'md', size: 2048 };
  const second = (row) => browseRow(row).children[1].children[1].textContent;
  assert.equal(second(file), '2 KB');
  assert.match(second({ ...file, mtime: 1e9 }), /^changed \S.* · 2 KB$/);
  const listed = (at) => fileRow({ id: 'd1', at, by: 'opened' }, '', '').children[1].children[1].children[0].trim();
  assert.equal(listed(0), 'opened');
  assert.match(listed(1e9), /^opened \S/);
});
