'use strict';

// Tests for how the Documents tab lists a conversation's files (prototype/docfiles.js). Run from the repo root:
//   node --test setup/transcript-reader/docfiles.test.js
// The file runs in a bare sandbox: its functions take the entries (as sessionDocuments gives them) and data.documents.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const docfiles = vm.runInNewContext(fs.readFileSync(path.join(__dirname, 'prototype', 'docfiles.js'), 'utf8') + '\ndocfiles', { String, Map, Set, Math });

// Entries come oldest-named first; each document has a name, a folder and a kind (markdown has none).
const world = (specs) => {
  const docs = {};
  const entries = specs.map(([name, dir, at, kind], i) => {
    const id = `d${i}`;
    docs[id] = { id, name, dir, ...(kind ? { kind } : {}) };
    return { id, at, index: i };
  });
  return { docs, entries };
};
// What the sandbox builds has the sandbox's own Object and Array, which deepEqual tells from this file's.
const plain = (value) => JSON.parse(JSON.stringify(value));
const names = (list, docs) => Array.from(list, (e) => docs[e.id].name);
const ids = (list) => Array.from(list, (e) => e.id);

test('title: a folder is named by its own last part, and a bland one keeps its parent', () => {
  assert.equal(docfiles.title('~/workspace/base/handoffs'), 'base/handoffs');
  assert.equal(docfiles.title('~/workspace/base/release-1-screens'), 'release-1-screens');
  assert.equal(docfiles.title('~/context'), 'context', 'nothing above it to add');
  assert.equal(docfiles.title('~'), '~');
  assert.equal(docfiles.title('~/.'), '~', 'a file directly in the home folder is shown as ~/.');
  assert.equal(docfiles.title('/tmp/sketches'), 'sketches');
  assert.equal(docfiles.title('/'), '/');
});

test('above and tail: the part of the path that is not the title, clipped from the left', () => {
  assert.equal(docfiles.above('~/workspace/base/handoffs', 40), '~/workspace');
  assert.equal(docfiles.above('~/workspace/base/release-1-screens', 40), '~/workspace/base');
  assert.equal(docfiles.above('/tmp/a/b', 40), '/tmp/a');
  assert.equal(docfiles.above('~/aaaa/bbbb/cccc/dddd/eeee', 12), '…b/cccc/dddd', 'the end is kept, with an ellipsis where it was cut');
  assert.equal(docfiles.above('~/.treehouse/firstmate-0b1c2d/2/firstmate/data/x', 60), '~/…/firstmate/data', 'a worktree prefix is shortened');
  assert.equal(docfiles.tail('~/.treehouse/firstmate-0b1c2d/2/firstmate/data/x', 60), '~/…/firstmate/data/x');
  assert.equal(docfiles.tail('~/a/b', 44), '~/a/b');
  assert.equal(docfiles.tail('~/aaaa/bbbb/cccc', 8).length, 8);
  assert.ok(docfiles.tail('~/aaaa/bbbb/cccc', 8).startsWith('…'));
});

test('groups: a folder with two files is a group, newest first; lone files share one last group', () => {
  const { docs, entries } = world([
    ['a.md', '~/x/alpha', 10],
    ['b.md', '~/x/beta', 20],
    ['c.md', '~/x/alpha', 30],
    ['d.md', '~/x/gamma', 40],
    ['e.md', '~/x/beta', 50],
    ['f.md', '~/x/beta', 15],
  ]);
  const groups = docfiles.groups(entries, docs);
  assert.deepEqual(Array.from(groups, (g) => g.key), ['~/x/beta', '~/x/alpha', docfiles.SINGLE], 'newest group first, the single files last');
  assert.deepEqual(names(groups[0].files, docs), ['e.md', 'b.md', 'f.md'], 'each group newest named first');
  assert.deepEqual(names(groups[1].files, docs), ['c.md', 'a.md']);
  assert.deepEqual(names(groups[2].files, docs), ['d.md']);
  assert.equal(groups[0].at, 50);
  assert.equal(groups[2].single, true);
  assert.equal(groups[0].single, false);
  assert.equal(groups[2].dir, null);
});

test('groups: every file appears once, and a conversation of lone files is one group', () => {
  const { docs, entries } = world([['a.md', '~/p'], ['b.md', '~/q'], ['c.md', '~/r']].map((x, i) => [...x, i]));
  const groups = docfiles.groups(entries, docs);
  assert.equal(groups.length, 1);
  assert.equal(groups[0].single, true);
  assert.deepEqual(names(groups[0].files, docs), ['c.md', 'b.md', 'a.md']);
  assert.deepEqual(plain(docfiles.groups([], {})), []);
});

test('groups: files named at the same time keep the later-named first, and a missing time counts as the oldest', () => {
  const { docs, entries } = world([['a.md', '~/x', 5], ['b.md', '~/x', 5], ['c.md', '~/x', undefined]]);
  const [g] = docfiles.groups(entries, docs);
  assert.deepEqual(names(g.files, docs), ['b.md', 'a.md', 'c.md']);
});

test('opened: the newest folder on a wide screen, none on a phone, and always the folder of a file just opened', () => {
  const { docs, entries } = world([['a.md', '~/x/alpha', 10], ['b.md', '~/x/alpha', 20], ['c.md', '~/x/beta', 30], ['d.md', '~/x/beta', 40], ['e.md', '~/x/gamma', 5]]);
  const groups = docfiles.groups(entries, docs);
  assert.deepEqual([...docfiles.opened(groups, null, true)], ['~/x/beta']);
  assert.deepEqual([...docfiles.opened(groups, null, false)], [], 'a phone starts folded, so the first screen is the whole set');
  assert.deepEqual([...docfiles.opened(groups, 'd1', false)], ['~/x/alpha']);
  assert.deepEqual([...docfiles.opened(groups, 'd4', true)].sort(), ['~/x/beta', docfiles.SINGLE].sort(), 'a lone file opens the group of lone files');
  assert.deepEqual([...docfiles.opened(groups, 'nope', true)], ['~/x/beta'], 'a file the list does not hold opens nothing more');
  assert.deepEqual([...docfiles.opened([], null, true)], []);
});

test('narrowing: a word or a type, not an empty query or All', () => {
  assert.equal(docfiles.narrowing('', 'all'), false);
  assert.equal(docfiles.narrowing('   ', 'all'), false);
  assert.equal(docfiles.narrowing(undefined, undefined), false);
  assert.equal(docfiles.narrowing('prd', 'all'), true);
  assert.equal(docfiles.narrowing('', 'image'), true);
});

test('counts and kindOf: markdown unless the document says another kind (html, image, code, text, note)', () => {
  const { docs, entries } = world([['a.md', '~/x', 1], ['b.html', '~/x', 2, 'html'], ['c.png', '~/x', 3, 'image'], ['d.png', '~/x', 4, 'image'], ['e.md', '~/x', 5, 'md']]);
  assert.deepEqual(plain(docfiles.counts(entries, docs)), { all: 5, md: 2, html: 1, image: 2, code: 0, text: 0, note: 0 });
  assert.equal(docfiles.kindOf(docs.d0), 'md');
  assert.equal(docfiles.kindOf(docs.d1), 'html');
  assert.deepEqual(plain(docfiles.counts([], {})), { all: 0, md: 0, html: 0, image: 0, code: 0, text: 0, note: 0 });
  const more = world([['run.py', '~/x', 1, 'code'], ['b.py', '~/x', 2, 'code'], ['n.txt', '~/x', 3, 'text'], ['z.zip', '~/x', 4, 'note'], ['a.md', '~/x', 5]]);
  assert.deepEqual(plain(docfiles.counts(more.entries, more.docs)), { all: 5, md: 1, html: 0, image: 0, code: 2, text: 1, note: 1 });
  assert.deepEqual(names(docfiles.find(more.entries, more.docs, '', 'code'), more.docs), ['b.py', 'run.py'], 'the type filter finds code, newest first');
  assert.deepEqual(names(docfiles.find(more.entries, more.docs, 'zip', 'note'), more.docs), ['z.zip']);
  assert.equal(docfiles.iconKind({ kind: 'note', why: 'secret' }), 'secret', 'a note for a file that may hold secrets keeps the secret icon');
  assert.equal(docfiles.iconKind({ kind: 'note', why: 'binary' }), 'note');
  assert.equal(docfiles.iconKind({ kind: 'code' }), 'code');
  assert.equal(docfiles.iconKind({}), 'md');
  const odd = world([['a.bin', '~/x', 1, 'something-new']]);
  assert.equal(docfiles.counts(odd.entries, odd.docs).md, 1, 'a kind this page does not know is counted as the Markdown it used to be, never as nothing');
});

test('find: every word in the name or the folder, any order, any case, newest first; a type narrows it', () => {
  const { docs, entries } = world([
    ['report.md', '~/demo/context', 10],
    ['report.md', '~/demo/reviews', 20],
    ['mock.png', '~/demo/screens', 30, 'image'],
    ['PRD.md', '~/demo/context', 40],
    ['index.html', '~/demo/screens', 50, 'html'],
  ]);
  assert.deepEqual(ids(docfiles.find(entries, docs, 'report', 'all')), ['d1', 'd0'], 'newest first');
  assert.deepEqual(ids(docfiles.find(entries, docs, 'context prd', 'all')), ['d3'], 'a word may be in the folder, in any order');
  assert.deepEqual(ids(docfiles.find(entries, docs, 'SCREENS', 'all')), ['d4', 'd2']);
  assert.deepEqual(ids(docfiles.find(entries, docs, '', 'image')), ['d2'], 'a type alone lists its files');
  assert.deepEqual(ids(docfiles.find(entries, docs, 'screens', 'html')), ['d4']);
  assert.deepEqual(plain(docfiles.find(entries, docs, 'report zzz', 'all')), []);
  assert.equal(docfiles.find(entries, docs, '', 'all').length, 5, 'no words and no type is everything');
});

test('marks: where the words are, merged, in order, over the original letters', () => {
  assert.deepEqual(plain(docfiles.marks('Release-1 PRD.md', 'prd')), [[10, 13]]);
  assert.deepEqual(plain(docfiles.marks('abcabc', 'abc')), [[0, 6]], 'touching hits are one mark');
  assert.deepEqual(plain(docfiles.marks('release notes', 'notes release')), [[0, 7], [8, 13]]);
  assert.deepEqual(plain(docfiles.marks('aaaa', 'aa aaa')), [[0, 4]], 'overlapping hits are one mark');
  assert.deepEqual(plain(docfiles.marks('nothing here', 'zzz')), []);
  assert.deepEqual(plain(docfiles.marks('anything', '')), []);
  assert.deepEqual(plain(docfiles.marks('İstanbul.md', 'md')), [], 'a letter that lowers to two characters moves the offsets: no marks rather than wrong ones');
});

// ------------------------------------------------------------------------------------------------------ by task (a leader's conversation)

const HOME = '~/.treehouse/h/2/firstmate';
const leader = (tasks = {}) => ({ dir: HOME, tasks });
const session = (extra = {}) => ({ exchanges: [], ...extra });

test('mode: by task only for a leader, by folder for every other conversation whatever was chosen', () => {
  assert.equal(docfiles.mode(session({ leader: leader() }), null), 'task', 'a leader opens by task before anything is chosen');
  assert.equal(docfiles.mode(session({ leader: leader() }), 'task'), 'task');
  assert.equal(docfiles.mode(session({ leader: leader() }), 'folder'), 'folder', 'the choice is kept');
  assert.equal(docfiles.mode(session({ leader: leader() }), 'junk'), 'task', 'a value nobody wrote is no choice');
  assert.equal(docfiles.mode(session(), 'task'), 'folder', 'a worker has no tasks');
  assert.equal(docfiles.mode(session({ leader: {} }), 'task'), 'folder', 'a leader record with no home names nothing');
  assert.equal(docfiles.mode(null, 'task'), 'folder');
  assert.equal(docfiles.isLeader(session({ leader: leader() })), true);
  assert.equal(docfiles.isLeader(session()), false);
  assert.equal(docfiles.pref('folder'), 'folder');
  assert.equal(docfiles.pref(undefined), 'task');
});

test('taskOf and inside: the first folder under the home data folder is the task, and the folders below it are where the file is', () => {
  const l = leader();
  assert.equal(docfiles.taskOf(`${HOME}/data/reader-x`, l), 'reader-x');
  assert.equal(docfiles.taskOf(`${HOME}/data/reader-x/ship/img`, l), 'reader-x');
  assert.equal(docfiles.taskOf(`${HOME}/data`, l), null, 'a file directly in data/ is in no task');
  assert.equal(docfiles.taskOf(`${HOME}/projects/base`, l), null);
  assert.equal(docfiles.taskOf(`${HOME}/database/x`, l), null, 'a folder whose name only begins with data');
  assert.equal(docfiles.taskOf('~/.treehouse/h/3/firstmate/data/reader-x', l), null, 'another home is not this leader\'s');
  assert.equal(docfiles.taskOf(`${HOME}/data/reader-x`, null), null);
  assert.equal(docfiles.inside(`${HOME}/data/reader-x`, l), '');
  assert.equal(docfiles.inside(`${HOME}/data/reader-x/ship/img`, l), 'ship/img');
  assert.equal(docfiles.inside(`${HOME}/projects/base`, l), '');
});

test('task: the backlog row gives the title and state, and a folder with no row shows by its id', () => {
  const l = leader({ a: { title: 'Task A', state: 'In flight' }, b: { more: 3 } });
  assert.deepEqual(plain(docfiles.task('a', l)), { id: 'a', title: 'Task A', state: 'In flight', known: true, more: 0 });
  assert.deepEqual(plain(docfiles.task('b', l)), { id: 'b', title: 'b', state: '', known: false, more: 3 }, 'a record that only says it was cut is not a backlog row');
  assert.deepEqual(plain(docfiles.task('c', l)), { id: 'c', title: 'c', state: '', known: false, more: 0 });
  assert.deepEqual(plain(docfiles.task('d', leader())), { id: 'd', title: 'd', state: '', known: false, more: 0 });
});

test('taskGroups: files named or not, a task with no backlog row, files in no task, newest group first and Other files last', () => {
  const l = leader({ a: { title: 'Task A', state: 'In flight' }, old: { title: 'Old', state: 'Done' } });
  const { docs, entries } = world([
    ['a1.md', `${HOME}/data/a`, 10],                  // named, then changed
    ['a2.png', `${HOME}/data/a/shots`, 50, 'image'],   // never named: listed by its change time
    ['o1.md', `${HOME}/data/old`, 90],
    ['n1.md', `${HOME}/data/no-row`, 70],
    ['x1.md', `${HOME}/projects/base`, 99],            // named, in no task: newest of all, still last
    ['loose.md', `${HOME}/data`, 5],
  ]);
  const groups = docfiles.taskGroups(entries, docs, l);
  assert.deepEqual(Array.from(groups, (g) => g.key), ['old', 'no-row', 'a', docfiles.OTHER], 'newest first whatever the state; Other files last');
  assert.deepEqual(Array.from(groups, (g) => g.at), [90, 70, 50, 99]);
  assert.deepEqual(names(groups[2].files, docs), ['a2.png', 'a1.md'], 'newest first inside a task');
  assert.equal(groups[0].task.state, 'Done');
  assert.equal(groups[1].task.known, false, 'a missing backlog row keeps its folder as a task, titled by its id');
  assert.equal(groups[1].task.title, 'no-row');
  assert.deepEqual([groups[3].other, groups[3].task, names(groups[3].files, docs)], [true, null, ['x1.md', 'loose.md']]);
  assert.equal(groups.every((g) => g.single === false), true);
});

test('taskGroups: a conversation with no file in a task has only Other files, and no entry means no group', () => {
  const l = leader();
  const { docs, entries } = world([['x.md', '~/elsewhere', 1]]);
  assert.deepEqual(Array.from(docfiles.taskGroups(entries, docs, l), (g) => g.key), [docfiles.OTHER]);
  assert.deepEqual(plain(docfiles.taskGroups([], {}, l)), []);
});

test('taskGroups: two tasks with the same newest time keep a steady order', () => {
  const l = leader();
  const { docs, entries } = world([['a.md', `${HOME}/data/zz`, 5], ['b.md', `${HOME}/data/aa`, 5]]);
  assert.deepEqual(Array.from(docfiles.taskGroups(entries, docs, l), (g) => g.key), ['aa', 'zz']);
});

test('find by task: the words also match the task id and its title, with the folder and the name', () => {
  const l = leader({ 'reader-task-tags-design': { title: 'Brainstorm task tags with the captain', state: 'In flight' } });
  const { docs, entries } = world([
    ['brief.md', `${HOME}/data/reader-task-tags-design`, 10],
    ['brief.md', `${HOME}/data/other-task`, 20],
    ['notes.md', `${HOME}/data`, 30],
  ]);
  const extra = (d) => docfiles.taskText(d, l);
  assert.deepEqual(ids(docfiles.find(entries, docs, 'brainstorm brief', 'all', extra)), ['d0'], 'a word of the title');
  assert.deepEqual(ids(docfiles.find(entries, docs, 'tags-design', 'all', extra)), ['d0'], 'a word of the id');
  assert.deepEqual(ids(docfiles.find(entries, docs, 'brainstorm', 'all')), [], 'by folder, the title is not searched');
  assert.deepEqual(ids(docfiles.find(entries, docs, 'brief', 'all', extra)), ['d1', 'd0'], 'newest first');
  assert.equal(docfiles.taskText(docs.d2, l), '', 'a file in no task adds no words');
  assert.equal(docfiles.taskText(docs.d0, l), 'reader-task-tags-design Brainstorm task tags with the captain');
});

test('where: a match shows its task and the folder inside it, or its own folder when it is in none', () => {
  const l = leader({ a: { title: 'Task A', state: 'Done' } });
  assert.equal(docfiles.where({ dir: `${HOME}/data/a` }, l), 'a · Task A');
  assert.equal(docfiles.where({ dir: `${HOME}/data/a/ship` }, l), 'a · Task A · ship');
  assert.equal(docfiles.where({ dir: `${HOME}/data/b` }, l), 'b', 'no title to add when there is no row');
  assert.equal(docfiles.where({ dir: '~/x/y' }, l), '~/x/y');
});

test('opened: the newest task opens on a wide screen, and the task holding the open file when one was chosen', () => {
  const l = leader();
  const { docs, entries } = world([['a.md', `${HOME}/data/a`, 5], ['b.md', `${HOME}/data/b`, 9], ['c.md', `${HOME}/data/c`, 1]]);
  const groups = docfiles.taskGroups(entries, docs, l);
  assert.deepEqual(Array.from(docfiles.opened(groups, null, true)), ['b']);
  assert.deepEqual(Array.from(docfiles.opened(groups, null, false)), [], 'a phone starts with every task folded');
  assert.deepEqual(Array.from(docfiles.opened(groups, 'd2', false)), ['c']);
});

test('tocKeeper: a contents list the owner opened stays open through every redraw, until it is closed or an item is chosen', () => {
  const keep = docfiles.tocKeeper();
  assert.equal(keep.opened('s:a', false), false, 'a document opens with its list folded');
  keep.set('s:a', true);  // a tap on Contents
  for (let build = 0; build < 5; build++) assert.equal(keep.opened('s:a', false), true, `redraw ${build}: the list the owner opened is still open`);
  keep.set('s:a', false);  // a tap on it again, or on an item
  assert.equal(keep.opened('s:a', false), false, 'closed by the owner, it stays closed through the redraws');
  assert.equal(keep.opened('s:a', false), false);
});

test('tocKeeper: another document starts folded, and a stale element cannot change the one on screen', () => {
  const keep = docfiles.tocKeeper();
  keep.opened('s:a', false); keep.set('s:a', true);
  assert.equal(keep.opened('s:b', false), false, 'the next document does not inherit an open list');
  keep.set('s:a', true);  // the old document's element reporting late
  assert.equal(keep.opened('s:b', false), false);
  assert.equal(keep.opened('s:a', false), false, 'and going back to the first one starts it folded too');
});

test('tocKeeper: beside the file (a wide window) the list is always open, and nothing is learned from it', () => {
  const keep = docfiles.tocKeeper();
  assert.equal(keep.opened('s:a', true), true);
  keep.set('s:a', false);
  assert.equal(keep.opened('s:a', true), true, 'beside the file it is open whatever was set');
  assert.equal(keep.opened('s:a', false), false, 'narrowed, it is folded: the wide layout never recorded an opening');
});

test('the expanded view and its panel: the contents by default, the choice kept, and the file browser for a file with no contents list', () => {
  assert.equal(docfiles.expandedPref(null), false, 'expanded is off until the owner turns it on');
  assert.equal(docfiles.expandedPref('0'), false);
  assert.equal(docfiles.expandedPref('1'), true);
  assert.equal(docfiles.sidePref(null), 'contents');
  assert.equal(docfiles.sidePref('files'), 'files');
  assert.equal(docfiles.sidePref('rubbish'), 'contents');
  assert.equal(docfiles.sideShows('contents', true), 'contents');
  assert.equal(docfiles.sideShows('files', true), 'files');
  assert.equal(docfiles.sideShows('contents', false), 'files', 'a page or picture has no contents: the file browser shows');
  assert.equal(docfiles.sideShows('files', false), 'files');
});

// ---- Files > Folder: browsing the folder the open file is in (the server's dir-list says what is in it; these are the parts that need no page)

const LISTING = {
  path: '/Users/someone/base/ex-lab/learning/plan/module4-build', shown: '~/base/ex-lab/learning/plan/module4-build', name: 'module4-build',
  parent: '/Users/someone/base/ex-lab/learning/plan', parent_name: 'plan', truncated: false,
  entries: [{ name: 'prototype', kind: 'dir', size: 0, mtime: 5 }, { name: 'tickets', kind: 'dir', size: 0, mtime: 6 }, { name: 'MAP.md', kind: 'md', size: 2048, mtime: 7 }, { name: 'sketch.html', kind: 'html', size: 90, mtime: 8 }],
};

test('folder: which way the panel shows is the groups until the owner chooses the folder', () => {
  assert.equal(docfiles.viewPref(null), 'groups');
  assert.equal(docfiles.viewPref('folder'), 'folder');
  assert.equal(docfiles.viewPref('groups'), 'groups');
  assert.equal(docfiles.viewPref('rubbish'), 'groups');
});

test('folder: the folder to show is the one the open file is in, from its full path (the ~ form of dir is not a path to ask for)', () => {
  assert.equal(docfiles.folderOf({ path: '/Users/someone/base/ex-lab/learning/plan/module4-build/MAP.md', dir: '~/base/ex-lab/learning/plan/module4-build' }), '/Users/someone/base/ex-lab/learning/plan/module4-build');
  assert.equal(docfiles.folderOf({ path: '/top.md' }), '', 'a file at the root of the disk has no folder worth asking for');
  assert.equal(docfiles.folderOf({ name: 'x.md', dir: '~/x' }), '', 'a document with no path (the hosted copy) has none');
  assert.equal(docfiles.folderOf({ path: 'relative/x.md' }), '');
  assert.equal(docfiles.folderOf(null), '');
});

test('folder: a row for each entry, folders first as the server sent them, the file on screen marked, and a full path to ask for', () => {
  const rows = plain(docfiles.folderRows(LISTING, LISTING.path + '/MAP.md'));
  assert.deepEqual(rows.map((r) => [r.name, r.kind, r.dir, r.current]), [['prototype', 'dir', true, false], ['tickets', 'dir', true, false], ['MAP.md', 'md', false, true], ['sketch.html', 'html', false, false]]);
  assert.equal(rows[0].path, LISTING.path + '/prototype');
  assert.equal(rows[2].path, LISTING.path + '/MAP.md');
  assert.equal(rows[2].size, 2048);
  assert.deepEqual(plain(docfiles.folderRows(null, '')), [], 'nothing listed yet');
  assert.equal(plain(docfiles.folderRows({ path: '/a/b/', entries: [{ name: 'c.md', kind: 'md' }] }, '')).map((r) => r.path)[0], '/a/b/c.md', 'a path with a closing slash does not double it');
  assert.equal(docfiles.folderRows(LISTING, LISTING.path + '/tickets').some((r) => r.current), false, 'a folder is never "the file on screen"');
});

test('folder: the way up is named for the folder above, and there is none at the top of the home folder', () => {
  assert.deepEqual(plain(docfiles.upRow(LISTING)), { path: '/Users/someone/base/ex-lab/learning/plan', label: 'Go up to plan' });
  assert.equal(docfiles.upRow({ ...LISTING, parent: null, parent_name: null }), null);
  assert.equal(docfiles.upRow(null), null);
  assert.equal(docfiles.upRow({ parent: '/Users', parent_name: null }).label, 'Go up to /Users', 'a parent with no name is named by its path');
});

test('folder: the path line is the folder as written, with a closing slash', () => {
  assert.equal(docfiles.folderLine(LISTING), '~/base/ex-lab/learning/plan/module4-build/');
  assert.equal(docfiles.folderLine({ shown: '~', path: '/Users/someone' }), '~/', 'the home folder itself');
  assert.equal(docfiles.folderLine({ shown: '/tmp/scratch', path: '/tmp/scratch' }), '/tmp/scratch/');
  assert.equal(docfiles.folderLine(null), '');
});

test('folder: the count line says how many folders and files are in it, and when there are more than are shown', () => {
  assert.equal(docfiles.folderCount(LISTING), '2 folders, 2 files');
  assert.equal(docfiles.folderCount({ entries: [{ kind: 'dir' }] }), '1 folder');
  assert.equal(docfiles.folderCount({ entries: [{ kind: 'md' }] }), '1 file');
  assert.equal(docfiles.folderCount({ entries: [{ kind: 'md' }, { kind: 'dir' }], truncated: true }), '1 folder, 1 file shown, there are more');
  assert.equal(docfiles.folderCount({ entries: [] }), 'Nothing in this folder');
  assert.equal(docfiles.folderCount(null), 'Nothing in this folder');
  assert.equal(docfiles.folderCount({ entries: [{ kind: 'code' }, { kind: 'text' }, { kind: 'binary' }, { kind: 'secret' }, { kind: 'dir' }] }), '1 folder, 4 files', 'a file of every kind is counted: none is left out');
});

test('code and text view: the lines a file is drawn in, the line numbers, and the line range of a selection', () => {
  assert.equal(docfiles.lines('a\r\nb\rc\n'), 'a\nb\nc\n', 'every kind of line end is one, as an HTML parser reads it');
  assert.equal(docfiles.lineCount(''), 0, 'an empty file has no line');
  assert.equal(docfiles.lineCount('one'), 1);
  assert.equal(docfiles.lineCount('one\n'), 1, 'a closing line end does not start another line');
  assert.equal(docfiles.lineCount('one\ntwo'), 2);
  assert.equal(docfiles.lineCount('one\n\n'), 2, 'a blank line is a line');
  assert.equal(docfiles.lineCount('\n'), 1);
  assert.equal(docfiles.lineCount('a\r\nb\r\nc'), 3, 'CRLF');
  assert.equal(docfiles.lineCount('a\rb\rc\r'), 3, 'a bare carriage return too');
  assert.equal(docfiles.gutter(0), '');
  assert.equal(docfiles.gutter(1), '1');
  assert.equal(docfiles.gutter(12), '1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n11\n12');
  assert.equal(docfiles.gutter(50000).split('\n').length, 50000);
  assert.equal(docfiles.lineRange('', ''), '', 'nothing selected');
  assert.equal(docfiles.lineRange('a\nb\n', 'words'), 'line 3');
  assert.equal(docfiles.lineRange('a\nb\nstart of ', 'a line'), 'line 3', 'a selection inside one line');
  assert.equal(docfiles.lineRange('a\n', 'b\nc\nd'), 'lines 2 to 4');
  assert.equal(docfiles.lineRange('', 'a\nb\n'), 'lines 1 to 2', 'a closing line end in the selection is not a line');
  assert.equal(docfiles.lineRange('', 'a\n'), 'line 1');
});

test('code and text view: colours are for a file of a language and of a size a page can draw; a bigger one is whole and plain', () => {
  assert.equal(docfiles.coloured('x'.repeat(1000), 'python'), true);
  assert.equal(docfiles.coloured('x'.repeat(docfiles.COLOUR_MAX), 'python'), true, 'up to the limit');
  assert.equal(docfiles.coloured('x'.repeat(docfiles.COLOUR_MAX + 1), 'python'), false);
  assert.equal(docfiles.coloured('x', ''), false, 'a text file has no language');
  assert.equal(docfiles.coloured('x', undefined), false);
  assert.equal(docfiles.COLOUR_MAX, 256 * 1024);
});

test('code and text view: sizes and what a note says in place of a file that is not shown', () => {
  assert.equal(docfiles.sizeText(0), '0 bytes');
  assert.equal(docfiles.sizeText(1), '1 byte');
  assert.equal(docfiles.sizeText(1023), '1023 bytes');
  assert.equal(docfiles.sizeText(1024), '1 KB');
  assert.equal(docfiles.sizeText(1536), '2 KB');
  assert.equal(docfiles.sizeText(1024 * 1024), '1.0 MB');
  assert.equal(docfiles.sizeText(3.5 * 1024 * 1024), '3.5 MB');
  assert.match(docfiles.noteText({ why: 'secret' }), /^This file may hold secrets, so the reader does not show it\. Open it in the editor\.$/);
  assert.equal(docfiles.noteText({ why: 'big', size: 3.5 * 1024 * 1024, limit: 2 * 1024 * 1024 }), 'This file is 3.5 MB, over the 2.0 MB the reader shows. Open it in the editor.');
  assert.equal(docfiles.noteText({ why: 'big', size: 2 * 1024 * 1024 + 1, limit: 2 * 1024 * 1024 }), 'This file is just over the 2.0 MB the reader shows. Open it in the editor.', 'a file a byte over says so, not "2.0 MB, over 2.0 MB"');
  assert.equal(docfiles.noteText({ why: 'binary' }), 'This file is not text, so the reader cannot show it. Open it in the editor.');
  assert.equal(docfiles.noteText({}), docfiles.noteText({ why: 'binary' }), 'a reason this page does not know reads as the plainest one');
  assert.equal(docfiles.noteText(null), docfiles.noteText({ why: 'binary' }));
});

// ---- Files > Folder: the search box and the pinned folders (the server's dir-find and folder-pins say what is found and pinned; these are the parts that need no page)

test('find: the box runs a search for words and not for nothing, and says when the server would refuse what is typed', () => {
  assert.deepEqual(plain(docfiles.findInput('  engines ')), { run: true, text: 'engines', hint: '' });
  assert.deepEqual(plain(docfiles.findInput('')), { run: false, text: '', hint: '' });
  assert.deepEqual(plain(docfiles.findInput('   ')), { run: false, text: '', hint: '' });
  assert.deepEqual(plain(docfiles.findInput(null)), { run: false, text: '', hint: '' });
  assert.equal(docfiles.findInput('a b c d e').run, true, 'five words');
  const six = docfiles.findInput('a b c d e f');
  assert.deepEqual([six.run, six.hint], [false, 'Use at most 5 words and 80 letters.']);
  assert.equal(docfiles.findInput('x'.repeat(80)).run, true);
  assert.equal(docfiles.findInput('x'.repeat(81)).run, false);
  assert.equal(docfiles.FIND_MAX_LETTERS, 80);
  assert.equal(docfiles.FIND_MAX_WORDS, 5);
});

test('find: a path\'s folder', () => {
  assert.equal(docfiles.parentOf('/Users/x/work/plan'), '/Users/x/work');
  assert.equal(docfiles.parentOf('/Users/x/work/plan/'), '/Users/x/work');
  assert.equal(docfiles.parentOf('/work'), '/');
  assert.equal(docfiles.parentOf('/'), '');
  assert.equal(docfiles.parentOf('work'), '');
  assert.equal(docfiles.parentOf(null), '');
});

const FOUND = {
  path: '/Users/x/work', shown: '~/work', name: 'work', q: 'engine', truncated: false, partial: false,
  results: [{ name: 'engines', kind: 'dir', path: '/Users/x/work/plan/docs/engines', where: 'plan/docs' }, { name: 'engine-notes.txt', kind: 'text', path: '/Users/x/work/engine-notes.txt', where: '' }, { name: '.env', kind: 'secret', path: '/Users/x/work/.env', where: '' }],
};

test('find: a row for each match as the server sent them (best first), what each is, where it is and the folder a file is in', () => {
  const rows = plain(docfiles.foundRows(FOUND));
  assert.deepEqual(rows.map((r) => [r.name, r.kind, r.dir, r.where, r.parent]), [
    ['engines', 'dir', true, 'plan/docs', '/Users/x/work/plan/docs'],
    ['engine-notes.txt', 'text', false, '', '/Users/x/work'],
    ['.env', 'secret', false, '', '/Users/x/work'],
  ]);
  assert.equal(rows[0].path, '/Users/x/work/plan/docs/engines');
  assert.deepEqual(plain(docfiles.foundRows(null)), []);
  assert.deepEqual(plain(docfiles.foundRows({ results: [] })), []);
  assert.equal(docfiles.foundWhere(rows[0]), 'plan/docs');
  assert.equal(docfiles.foundWhere(rows[1]), 'in this folder', 'a match directly in the folder searched');
});

test('find: the count line says how many, that there are more, and the note says when the folder was too big to search all of', () => {
  assert.equal(docfiles.findCount(FOUND), '3 matches');
  assert.equal(docfiles.findCount({ results: [FOUND.results[0]] }), '1 match');
  assert.equal(docfiles.findCount({ results: [] }), '', 'nothing found: the line that says nothing is named so is the count');
  assert.equal(docfiles.findCount(null), '');
  assert.equal(docfiles.findCount({ ...FOUND, truncated: true }), '3 matches shown, there are more');
  assert.equal(docfiles.findNote(FOUND), '');
  assert.equal(docfiles.findNote(null), '');
  assert.match(docfiles.findNote({ ...FOUND, partial: true }), /^This folder is very big, so only part of it was searched\. Add more of the name, or go into a smaller folder\.$/);
  assert.equal(docfiles.findEmpty('engines', 'docs'), 'Nothing is named “engines” under docs.');
  assert.equal(docfiles.findEmpty('engines', ''), 'Nothing is named “engines” under this folder.');
  assert.equal(docfiles.findPlaceholder('docs'), 'Search inside docs');
  assert.equal(docfiles.findPlaceholder(''), 'Search this folder');
});

const PINS = [
  { path: '/Users/x/work/conn', name: 'conn', shown: '~/work/conn', pinned: 1, state: 'ok' },
  { path: '/Users/x/work/m1-garden-research/docs', name: 'docs', shown: '~/work/m1-garden-research/docs', pinned: 2, state: 'ok' },
  { path: '/Users/x/old', name: 'old', shown: '~/old', pinned: 3, state: 'gone' },
  { path: '/etc-link', name: 'etc-link', shown: '/etc-link', pinned: 4, state: 'blocked' },
  { path: '/Users/x/mount', name: 'Mount Point', shown: '~/mount', pinned: 5, state: 'slow' },
];

test('pins: the pinned folders whose name has the words typed, in the order they were pinned; the path is not searched (a folder under ~/work is not "work")', () => {
  assert.deepEqual(plain(docfiles.pinMatches(PINS, 'conn').map((p) => p.name)), ['conn']);
  assert.deepEqual(plain(docfiles.pinMatches(PINS, 'DOC').map((p) => p.name)), ['docs']);
  assert.deepEqual(plain(docfiles.pinMatches(PINS, 'point mount').map((p) => p.name)), ['Mount Point'], 'every word, any order and case');
  assert.deepEqual(plain(docfiles.pinMatches(PINS, 'work').map((p) => p.name)), [], 'the folders above a pin do not make it a match');
  assert.equal(docfiles.pinMatches(PINS, '').length, 5, 'nothing typed is every pin');
  assert.equal(docfiles.pinMatches(PINS, '   ').length, 5);
  assert.deepEqual(plain(docfiles.pinMatches(null, 'x')), []);
});

test('pins: a row for each, what a tap does (a folder that is gone or blocked is not opened, and says why), and the folder on screen marked', () => {
  const rows = plain(docfiles.pinRows(PINS, '/Users/x/work/conn'));
  assert.deepEqual(rows.map((r) => [r.name, r.state, r.opens, r.current, r.note]), [
    ['conn', 'ok', true, true, ''],
    ['docs', 'ok', true, false, ''],
    ['old', 'gone', false, false, 'Not there any more'],
    ['etc-link', 'blocked', false, false, 'The reader cannot open this folder'],
    ['Mount Point', 'slow', true, false, ''],
  ]);
  assert.equal(rows[1].shown, '~/work/m1-garden-research/docs');
  assert.equal(rows[1].path, '/Users/x/work/m1-garden-research/docs');
  assert.deepEqual(plain(docfiles.pinRows(null, '')), []);
  assert.equal(docfiles.pinRows([{ path: '/a/b' }], '')[0].name, '/a/b', 'a pin with no name is named by its path');
  assert.equal(docfiles.pinRows([{ path: '/a/b', name: 'b' }], '')[0].state, 'ok');
  assert.equal(docfiles.pinNote('ok'), '');
  assert.equal(docfiles.pinNote(undefined), '');
});

test('pins: the button of the path line pins the folder on screen, or unpins it when it is pinned, by the real path the server listed it by', () => {
  assert.deepEqual(plain(docfiles.pinButton(PINS, { path: '/Users/x/work/conn' })), { pinned: true, label: 'Unpin this folder' });
  assert.deepEqual(plain(docfiles.pinButton(PINS, { path: '/Users/x/work/other' })), { pinned: false, label: 'Pin this folder' });
  assert.deepEqual(plain(docfiles.pinButton([], { path: '/a' })), { pinned: false, label: 'Pin this folder' });
  assert.equal(docfiles.pinButton(PINS, null), null, 'no listing yet, nothing to pin');
  assert.equal(docfiles.pinButton(PINS, {}), null);
});

// taskDocuments is the page's own (template.html): cut out and run with machines.js, so this holds the list the Documents view draws.
test('by task, a conversation lists the task files it never named from its own machine only', () => {
  const page = fs.readFileSync(path.join(__dirname, 'prototype', 'template.html'), 'utf8');
  const cut = (name) => {
    const at = page.indexOf(`function ${name}(`);
    assert.ok(at >= 0, 'the page has ' + name);
    return page.slice(at, page.indexOf('\n  }\n', at) + 4);
  };
  const doc = (id, machine) => ({ id, dir: `${HOME}/data/a`, mtime: 10, ...(machine ? { machine } : {}) });
  const data = { documents: Object.fromEntries([doc('aaaaaaaaaa'), doc('sigma.bbbbbbbbbb', 'sigma'), doc('mbp.cccccccccc', 'mbp')].map((d) => [d.id, d])) };
  const script = [fs.readFileSync(path.join(__dirname, 'prototype', 'machines.js'), 'utf8'), cut('sessionDocuments'), cut('taskDocuments'), 'taskDocuments'].join('\n');
  const taskDocuments = vm.runInNewContext(script, { data });
  const listed = (session) => Array.from(taskDocuments({ exchanges: [], leader: { dir: HOME }, ...session }), (e) => e.id);
  assert.deepEqual(listed({}), ['aaaaaaaaaa'], 'this machine\'s conversation: this machine\'s files');
  assert.deepEqual(listed({ machine: 'sigma' }), ['sigma.bbbbbbbbbb'], 'another machine\'s: that machine\'s, though the folder has the same path here');
});

// A file opened from the Folder view can be on any machine, at the same path as a task folder of the conversation's machine.
test('by task, a file of another machine than the conversation is in no task, in the list, the find and the match line', () => {
  const page = fs.readFileSync(path.join(__dirname, 'prototype', 'template.html'), 'utf8');
  const line = (name) => {
    const at = page.indexOf(`\n  const ${name} = `);
    assert.ok(at >= 0, 'the page has ' + name);
    return page.slice(at, page.indexOf('\n', at + 1));
  };
  const doc = (id, machine) => ({ id, name: id + '.md', dir: `${HOME}/data/a`, mtime: 10, ...(machine ? { machine } : {}) });
  const docs = Object.fromEntries([doc('aaaaaaaaaa'), doc('sigma.bbbbbbbbbb', 'sigma')].map((d) => [d.id, d]));
  const entries = Object.keys(docs).map((id) => ({ id, at: 10, index: null }));
  const script = [fs.readFileSync(path.join(__dirname, 'prototype', 'machines.js'), 'utf8'), fs.readFileSync(path.join(__dirname, 'prototype', 'docfiles.js'), 'utf8'),
    'const byTask = () => true;', line('leaderOf'), line('documentGroups'), '({ documentGroups, leaderOf, docfiles })'].join('\n');
  const page_ = vm.runInNewContext(script, { data: { documents: docs }, String, Map, Set, Math });
  const l = leader({ a: { title: 'Task A', state: 'In flight' } });
  for (const [session, own, other] of [[{ leader: l }, 'aaaaaaaaaa', 'sigma.bbbbbbbbbb'], [{ machine: 'sigma', leader: l }, 'sigma.bbbbbbbbbb', 'aaaaaaaaaa']]) {
    const groups = Array.from(page_.documentGroups(session, entries), (g) => [g.task ? g.task.id : 'other', Array.from(g.files, (f) => f.id)]);
    assert.deepEqual(groups, [['a', [own]], ['other', [other]]]);
    const of = page_.leaderOf(session);
    assert.match(page_.docfiles.taskText(docs[own], of), /Task A/);
    assert.equal(page_.docfiles.taskText(docs[other], of), '', 'a find by the task\'s name does not match it');
    assert.match(page_.docfiles.where(docs[own], of), /Task A/);
    assert.doesNotMatch(page_.docfiles.where(docs[other], of), /Task A/);
  }
});
