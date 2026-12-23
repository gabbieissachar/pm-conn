'use strict';

// Tests for the pinned folders of Files > Folder (folderpins.js): the file they are kept in, the order, the limit, and what a damaged file does. Run from the repo root:
//   node --test setup/transcript-reader/folderpins.test.js
// The routes (what may be pinned, the pin list's states, the guard) are folderfind.test.js's.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const folderpins = require('./folderpins');

// Each test its own folder under the system's temp folder, left for the system to clear.
const scratch = () => fs.mkdtempSync(path.join(os.tmpdir(), 'reader-folderpins-'));
function store(options = {}) {
  const dir = scratch();
  let clock = 1000;
  const file = path.join(dir, 'out', 'folder-pins.json');
  const pins = folderpins.create({ file, now: () => (clock += 1), ...options });
  return { pins, file, dir, folder: path.dirname(file) };
}
const paths = (view) => view.pins.map((pin) => pin.path);
const add = (s, p) => s.pins.change({ op: 'add', path: p });
const remove = (s, p) => s.pins.change({ op: 'remove', path: p });

test('no file yet is no pins; the first pin makes the file, the folder 0700 and the file 0600, and says what it holds', () => {
  const s = store();
  assert.deepEqual(s.pins.read(), { rev: 0, pins: [] });
  assert.equal(fs.existsSync(s.file), false, 'reading writes nothing');
  const view = add(s, '/Users/x/work/plan');
  assert.deepEqual(paths(view), ['/Users/x/work/plan']);
  assert.equal(view.rev, 1);
  assert.deepEqual(view.added, { path: '/Users/x/work/plan', pinned: 1001 });
  assert.equal(fs.statSync(s.file).mode & 0o777, 0o600);
  assert.equal(fs.statSync(s.folder).mode & 0o777, 0o700);
  const saved = JSON.parse(fs.readFileSync(s.file, 'utf8'));
  assert.deepEqual(saved, { version: 1, rev: 1, pins: [{ path: '/Users/x/work/plan', pinned: 1001 }] });
  assert.deepEqual(Object.keys(saved.pins[0]).sort(), ['path', 'pinned'], 'a path and a time: nothing read from the folder');
  assert.deepEqual(fs.readdirSync(s.folder), ['folder-pins.json'], 'no half-written file is left beside it');
});

test('pins keep the order they were made in (a new one goes last), and are the same when read by another store on the same file', () => {
  const s = store();
  add(s, '/a/one'); add(s, '/a/two'); add(s, '/a/three');
  assert.deepEqual(paths(s.pins.read()), ['/a/one', '/a/two', '/a/three']);
  const other = folderpins.create({ file: s.file });
  assert.deepEqual(paths(other.read()), ['/a/one', '/a/two', '/a/three'], 'the file is the list: the computer and the phone read the same one');
  assert.equal(other.read().rev, 3);
  remove(s, '/a/two');
  add(s, '/a/two');
  assert.deepEqual(paths(other.read()), ['/a/one', '/a/three', '/a/two'], 'a pin removed and made again is a new pin');
});

test('pinning a pinned folder, or unpinning one that is not pinned, changes nothing (no new revision, no write)', () => {
  const s = store();
  add(s, '/a/one');
  const before = fs.statSync(s.file).mtimeMs;
  const again = add(s, '/a/one');
  assert.equal(again.rev, 1);
  assert.equal(again.added, undefined);
  const nothing = remove(s, '/a/never');
  assert.equal(nothing.rev, 1);
  assert.equal(nothing.removed, undefined);
  assert.equal(fs.statSync(s.file).mtimeMs, before);
  const gone = remove(s, '/a/one');
  assert.deepEqual(gone.pins, []);
  assert.equal(gone.rev, 2);
  assert.deepEqual(gone.removed, { path: '/a/one', pinned: 1001 });
});

test('a closing slash is not part of the folder: /a/one/ is /a/one, and the root stays the root', () => {
  const s = store();
  add(s, '/a/one/');
  assert.deepEqual(paths(s.pins.read()), ['/a/one']);
  assert.equal(add(s, '/a/one//').rev, 1, 'the same folder');
  remove(s, '/a/one/');
  assert.deepEqual(paths(s.pins.read()), []);
  add(s, '/');
  assert.deepEqual(paths(s.pins.read()), ['/']);
  assert.equal(folderpins.clean('/a/b///'), '/a/b');
  assert.equal(folderpins.clean('/'), '/');
});

test('at most the limit: one more is refused with 409 too_many and writes nothing; room made by unpinning is room', () => {
  const s = store({ maxPins: 3 });
  for (const p of ['/a', '/b', '/c']) add(s, p);
  assert.throws(() => add(s, '/d'), (e) => e instanceof folderpins.FolderPinError && e.status === 409 && e.code === 'too_many' && /3 folders are pinned already/.test(e.message));
  assert.deepEqual(paths(s.pins.read()), ['/a', '/b', '/c']);
  assert.equal(add(s, '/a').rev, 3, 'pinning one already there is not "one more"');
  remove(s, '/b');
  assert.deepEqual(paths(add(s, '/d')), ['/a', '/c', '/d']);
  assert.equal(folderpins.MAX_PINS, 20, 'twenty by default: a list for the few folders a person is in all the time');
  assert.equal(folderpins.create({ file: s.file }).MAX_PINS, 20);
});

test('only a real change is accepted: an operation and an absolute path, nothing more', () => {
  const s = store();
  const bad = (body, message) => assert.throws(() => s.pins.change(body), (e) => e instanceof folderpins.FolderPinError && e.status === 400 && message.test(e.message), JSON.stringify(body));
  bad(null, /Invalid request/);
  bad([], /Invalid request/);
  bad({}, /Invalid request/);
  bad({ op: 7, path: '/a' }, /Invalid request/);
  bad({ op: 'rename', path: '/a' }, /Unknown operation/);
  bad({ op: 'add' }, /Invalid path/);
  bad({ op: 'add', path: 7 }, /Invalid path/);
  bad({ op: 'add', path: '' }, /Invalid path/);
  bad({ op: 'add', path: 'relative/folder' }, /Invalid path/);
  bad({ op: 'add', path: '~/work' }, /Invalid path/);
  bad({ op: 'add', path: '/a/b\u0000c' }, /Invalid path/);
  bad({ op: 'add', path: '/' + 'x'.repeat(folderpins.MAX_PATH) }, /Invalid path/);
  bad({ op: 'add', path: '/a', extra: 1 }, /Unknown field/);
  bad({ op: 'remove', path: '/a', id: 'x' }, /Unknown field/);
  assert.equal(fs.existsSync(s.file), false, 'a refused change writes nothing');
  assert.throws(() => folderpins.create({}), TypeError);
});

test('a damaged file is not trusted and is not lost: it reads as no pins, and the first change keeps it beside the new file', () => {
  const s = store();
  fs.mkdirSync(s.folder, { recursive: true });
  for (const content of ['not json', '{"version":1,"rev":"x","pins":[]}', '{"version":1,"rev":2}', '[]']) {
    fs.writeFileSync(s.file, content);
    assert.deepEqual(s.pins.read(), { rev: 0, pins: [] }, content);
  }
  fs.writeFileSync(s.file, 'broken {');
  const view = add(s, '/a/one');
  assert.deepEqual(paths(view), ['/a/one']);
  assert.equal(fs.readFileSync(s.file + '.unreadable', 'utf8'), 'broken {', 'what was there is kept');
  assert.deepEqual(paths(s.pins.read()), ['/a/one']);
});

test('a file written by hand is cleaned when read: a pin that is not a path, a repeated one and any past the limit are left out', () => {
  const s = store({ maxPins: 3 });
  fs.mkdirSync(s.folder, { recursive: true });
  fs.writeFileSync(s.file, JSON.stringify({ version: 1, rev: 5, pins: [
    { path: '/a', pinned: 1 }, { path: 'relative', pinned: 2 }, { path: '/a', pinned: 3 }, { path: '/b/', pinned: 4 }, { path: '/c', pinned: 'x' }, null, { path: '/d', pinned: 6 }, { path: '/e', pinned: 7 }, { path: '/f', pinned: 8 },
  ] }));
  assert.deepEqual(s.pins.read(), { rev: 5, pins: [{ path: '/a', pinned: 1 }, { path: '/d', pinned: 6 }, { path: '/e', pinned: 7 }] });
});

test('the revision only goes up with a change, so a page can tell when another device changed the list', () => {
  const s = store();
  const revs = [s.pins.read().rev, add(s, '/a').rev, add(s, '/b').rev, add(s, '/a').rev, remove(s, '/zzz').rev, remove(s, '/a').rev];
  assert.deepEqual(revs, [0, 1, 2, 2, 2, 3]);
});
