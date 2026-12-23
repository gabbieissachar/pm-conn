'use strict';

// Tests for the folders a signed-in phone is held to when the setting names some (phonescope.js; with none it opens what the computer opens: phoneparity.test.js). Run from the repo root:
//   node --test setup/transcript-reader/phonescope.test.js
// Each test makes its own scratch "home folder" in a temporary folder; nothing of the real home is read, and no file is made here at all, only folders (and nothing named like a login or a key).

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const phonescope = require('./phonescope');

// A scratch home with the folders the defaults look at, and a few others.
function scratchHome() {
  const home = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'reader-phone-scope-')));
  for (const dir of [
    'workspace/conn/setup/transcript-reader/out', 'workspace/conn/docs', 'workspace/.hidden', 'workspace-other', 'Documents',
    // The homes Firstmate keeps here: the treehouse pool (one folder per pool, a worktree per number, each a home with its own data/) and the older ~/fm-homes.
    '.treehouse/firstmate-x/1/firstmate/data', '.treehouse/firstmate-x/2/firstmate/data/task-2', '.treehouse/firstmate-x/2/firstmate/state', '.treehouse/firstmate-y/1/firstmate/data',
    'fm-homes/main/data/task-1', 'fm-homes/main/state', 'fm-homes/ex-lab/data', 'fm-homes/ex-lab/config',
    // Folders that look a little like a home and are not one: a pool that is not Firstmate's, a worktree with no data/, a folder that is not named firstmate, a dot name in ~/fm-homes.
    '.treehouse/other-tool/1/firstmate/data', '.treehouse/firstmate-x/3/firstmate/config', '.treehouse/firstmate-x/4/not-firstmate/data', 'fm-homes/.hid/data',
  ]) {
    fs.mkdirSync(path.join(home, dir), { recursive: true });
  }
  return home;
}
const rel = (home, list) => list.map((p) => path.relative(home, p)).sort();
// What scratchHome() holds that the defaults pick up, as paths below the home.
const DEFAULTS = ['.treehouse/firstmate-x/1/firstmate/data', '.treehouse/firstmate-x/2/firstmate/data', '.treehouse/firstmate-y/1/firstmate/data', 'fm-homes/ex-lab/data', 'fm-homes/main/data', 'workspace'];
// The setting that asks for them.
const AT_DEFAULT = { CONN_READER_PHONE_ROOTS: '@default' };

test('with nothing set, or a blank setting, the phone is not narrowed and the scope names no folder', () => {
  const home = scratchHome();
  for (const env of [{}, { CONN_READER_PHONE_ROOTS: '' }, { CONN_READER_PHONE_ROOTS: '   ' }]) {
    const scope = phonescope.create({ home, env });
    assert.equal(scope.narrowed, false, JSON.stringify(env));
    assert.deepEqual(scope.roots(), [], JSON.stringify(env));
  }
  assert.equal(phonescope.create({ home, env: AT_DEFAULT }).narrowed, true);
  assert.equal(phonescope.create({ home, env: { CONN_READER_PHONE_ROOTS: '/no/such/folder' } }).narrowed, true, 'a setting whose folders are all missing still narrows');
});

test('with @default, the phone gets ~/workspace and the data/ folder of every Firstmate home (each ~/.treehouse/firstmate-*/<n>/firstmate/data and each ~/fm-homes/<name>/data), and nothing else', () => {
  const home = scratchHome();
  const scope = phonescope.create({ home, env: AT_DEFAULT });
  assert.deepEqual(rel(home, scope.roots()), DEFAULTS);
  assert.equal(scope.allows(path.join(home, 'workspace', 'conn', 'docs')), true);
  assert.equal(scope.allows(path.join(home, 'workspace')), true, 'the root itself');
  assert.equal(scope.allows(path.join(home, 'fm-homes', 'main', 'data', 'task-1')), true);
  assert.equal(scope.allows(path.join(home, '.treehouse', 'firstmate-x', '2', 'firstmate', 'data', 'task-2')), true, 'a report in a treehouse home');
  assert.equal(scope.allows(path.join(home, '.treehouse', 'firstmate-y', '1', 'firstmate', 'data')), true);
  for (const outside of [
    home, path.join(home, 'Documents'), path.join(home, 'fm-homes', 'main', 'state'), path.join(home, 'fm-homes', 'main'), path.join(home, 'fm-homes', 'ex-lab', 'config'), path.join(home, 'workspace-other'),
    path.join(home, 'fm-homes', '.hid', 'data'), path.join(home, '.ssh'), '/tmp', '/',
    path.join(home, '.treehouse'), path.join(home, '.treehouse', 'firstmate-x'), path.join(home, '.treehouse', 'firstmate-x', '2', 'firstmate'), path.join(home, '.treehouse', 'firstmate-x', '2', 'firstmate', 'state'),
    path.join(home, '.treehouse', 'firstmate-x', '3', 'firstmate', 'config'), path.join(home, '.treehouse', 'firstmate-x', '4', 'not-firstmate', 'data'), path.join(home, '.treehouse', 'other-tool', '1', 'firstmate', 'data'),
  ]) {
    assert.equal(scope.allows(outside), false, outside);
  }
});

test('a folder that does not exist is not a root, and a Firstmate home made later (in the treehouse pool or in ~/fm-homes) is a root with no restart', () => {
  const home = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'reader-phone-scope-')));
  const scope = phonescope.create({ home, env: AT_DEFAULT });
  assert.deepEqual(scope.roots(), [], 'no workspace, no ~/fm-homes, no treehouse pool');
  fs.mkdirSync(path.join(home, 'fm-homes', 'new-home', 'data'), { recursive: true });
  assert.deepEqual(rel(home, scope.roots()), ['fm-homes/new-home/data']);
  fs.mkdirSync(path.join(home, '.treehouse', 'firstmate-new', '1', 'firstmate', 'data'), { recursive: true });
  assert.deepEqual(rel(home, scope.roots()), ['.treehouse/firstmate-new/1/firstmate/data', 'fm-homes/new-home/data']);
  fs.mkdirSync(path.join(home, 'workspace'));
  assert.deepEqual(rel(home, scope.roots()), ['.treehouse/firstmate-new/1/firstmate/data', 'fm-homes/new-home/data', 'workspace']);
});

test('the defaults come from the folders on the disk and nothing else: an inherited FM_MAIN_HOME (or FM_HOME) adds no root, so the list is the same after every restart', () => {
  const home = scratchHome();
  const main = path.join(home, 'elsewhere', 'main-home');
  fs.mkdirSync(path.join(main, 'data'), { recursive: true });
  for (const env of [{}, { FM_MAIN_HOME: main }, { FM_MAIN_HOME: '~/elsewhere/main-home', FM_HOME: main }, { FM_MAIN_HOME: '/no/such/home' }]) {
    const scope = phonescope.create({ home, env: { ...AT_DEFAULT, ...env } });
    assert.deepEqual(rel(home, scope.roots()), DEFAULTS, JSON.stringify(env));
    assert.equal(scope.allows(path.join(main, 'data')), false, 'the main home named by the variable is not in the list unless it is one of the homes above: ' + JSON.stringify(env));
  }
});

test('CONN_READER_PHONE_ROOTS replaces the list; @default keeps the defaults in it; ~ is the home folder; a relative entry means nothing', () => {
  const home = scratchHome();
  const only = phonescope.create({ home, env: { CONN_READER_PHONE_ROOTS: '~/Documents' } });
  assert.deepEqual(rel(home, only.roots()), ['Documents']);
  assert.equal(only.allows(path.join(home, 'workspace', 'conn')), false, 'the defaults are gone');
  const plus = phonescope.create({ home, env: { CONN_READER_PHONE_ROOTS: `@default:${path.join(home, 'Documents')}` } });
  assert.deepEqual(rel(home, plus.roots()), [...DEFAULTS, 'Documents'].sort());
  const odd = phonescope.create({ home, env: { CONN_READER_PHONE_ROOTS: ' ::relative/dir: ~/workspace/conn/docs :/no/such/folder' } });
  assert.deepEqual(rel(home, odd.roots()), ['workspace/conn/docs'], 'blank, relative and missing entries are left out');
  const none = phonescope.create({ home, env: { CONN_READER_PHONE_ROOTS: '/no/such/folder' } });
  assert.deepEqual(none.roots(), [], 'a setting whose folders are all missing gives the phone no files at all, not the defaults');
  assert.equal(none.allows(path.join(home, 'workspace')), false);
});

test('a dot file or dot folder anywhere below a root is out of reach, and so is everything inside it', () => {
  const home = scratchHome();
  const scope = phonescope.create({ home, env: AT_DEFAULT });
  const w = (...parts) => path.join(home, 'workspace', ...parts);
  for (const dotted of [w('.hidden'), w('.hidden', 'a.md'), w('conn', '.git', 'config'), w('conn', 'docs', '.env'), w('.claude', 'settings.json'), w('conn', '.gitignore'), path.join(home, 'fm-homes', 'main', 'data', '.treehouse', 'x')]) {
    assert.equal(scope.allows(dotted), false, dotted);
  }
  assert.equal(scope.allows(w('conn', 'dot.in.the.middle.md')), true, 'a dot inside a name is not a dot name');
  assert.equal(scope.hides(w('conn'), '.git'), true);
  assert.equal(scope.hides(w('conn'), '.gitignore'), true);
  assert.equal(scope.hides(w('conn'), 'docs'), false);
  assert.equal(scope.hides(w('conn'), 'a.b'), false);
});

test('the dot rule is about the path below the root: a root that sits in a dot folder (named in the setting) can still be browsed', () => {
  const home = scratchHome();
  const fmHome = path.join(home, '.treehouse', 'firstmate-x', '1', 'firstmate', 'data');
  fs.mkdirSync(path.join(fmHome, 'task-9'), { recursive: true });
  const scope = phonescope.create({ home, env: { CONN_READER_PHONE_ROOTS: fmHome } });
  assert.equal(scope.allows(fmHome), true);
  assert.equal(scope.allows(path.join(fmHome, 'task-9')), true);
  assert.equal(scope.allows(path.join(fmHome, 'task-9', '.secret-dir', 'a')), false);
  assert.equal(scope.allows(path.join(home, '.treehouse', 'firstmate-x', '1', 'firstmate')), false, 'above the root');
});

test('the paths the reader keeps (its own out/, the passcode file and its sessions) are out of reach even inside a root, and hidden from a listing of their folder', () => {
  const home = scratchHome();
  const out = path.join(home, 'workspace', 'conn', 'setup', 'transcript-reader', 'out');
  const passcode = path.join(home, 'workspace', 'conn', 'passcode.json');
  const scope = phonescope.create({ home, env: AT_DEFAULT, denied: () => [out, passcode, passcode + '.sessions'] });
  assert.equal(scope.allows(out), false);
  assert.equal(scope.allows(path.join(out, 'passcode.json')), false);
  assert.equal(scope.allows(path.join(out, 'live', 'index.html')), false);
  assert.equal(scope.allows(passcode), false);
  assert.equal(scope.allows(passcode + '.sessions'), false);
  assert.equal(scope.allows(path.join(passcode + '.sessions', 'abc')), false);
  assert.equal(scope.allows(path.join(home, 'workspace', 'conn', 'setup', 'transcript-reader')), true, 'its parent is a plain folder');
  assert.equal(scope.allows(path.join(home, 'workspace', 'conn', 'setup', 'transcript-reader', 'outside.md')), true, 'a name that only starts like it');
  assert.equal(scope.hides(path.join(home, 'workspace', 'conn', 'setup', 'transcript-reader'), 'out'), true);
  assert.equal(scope.hides(path.join(home, 'workspace', 'conn', 'setup', 'transcript-reader'), 'README.md'), false);
  const hide = scope.hider();
  assert.deepEqual(['out', '.git', 'README.md'].map((name) => hide(path.join(home, 'workspace', 'conn', 'setup', 'transcript-reader'), name)), [true, true, false], 'hider() answers the same, looking the kept paths up once');
});

test('a link that leads out of a root is judged by where it leads: the caller gives real paths, and a real path outside the roots is refused', () => {
  const home = scratchHome();
  fs.symlinkSync(path.join(home, 'Documents'), path.join(home, 'workspace', 'to-documents'));
  const scope = phonescope.create({ home, env: AT_DEFAULT });
  const linked = path.join(home, 'workspace', 'to-documents');
  const real = fs.realpathSync.native(linked);
  assert.equal(real, path.join(home, 'Documents'));
  assert.equal(scope.allows(real), false, 'the target is outside every root');
  assert.equal(scope.rootOf(real), null);
});
