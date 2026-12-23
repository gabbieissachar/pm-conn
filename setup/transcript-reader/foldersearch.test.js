'use strict';

// Tests for the search box of Files > Folder (foldersearch.js): what a query is, how names are ranked, and the walk with its bounds. Run from the repo root:
//   node --test setup/transcript-reader/foldersearch.test.js
// The walk reads a made-up tree through the `readDir` it is given (no file system, no clock): the routes over real folders are folderfind.test.js's.

const test = require('node:test');
const assert = require('node:assert/strict');
const path = require('path');
const fs = require('./foldersearch');

const HOME = '/h';
// A tree as nested objects: an object is a folder, '->' a link, anything else a file. readDir answers like api.js's: { name, dir, file, link } for each entry, null for a folder that is not there.
function tree(spec, { slow = 0, clock = null } = {}) {
  const dirs = new Map();
  const add = (dir, node) => {
    dirs.set(dir, Object.entries(node).map(([name, value]) => {
      if (value === '->') return { name, dir: false, file: false, link: true };
      if (value === 'socket') return { name, dir: false, file: false, link: false };
      if (value && typeof value === 'object') { add(path.join(dir, name), value); return { name, dir: true, file: false, link: false }; }
      return { name, dir: false, file: true, link: false };
    }));
  };
  add(HOME, spec);
  const calls = [];
  let running = 0, most = 0;
  const readDir = async (dir) => {
    calls.push(dir);
    running += 1; most = Math.max(most, running);
    await new Promise((resolve) => setImmediate(resolve));
    if (clock) clock.t += slow;
    running -= 1;
    return dirs.has(dir) ? dirs.get(dir).map((e) => ({ ...e })) : null;
  };
  return { readDir, calls, most: () => most };
}
const run = (spec, query, options = {}) => {
  const world = tree(spec, options);
  const clock = options.clock;
  return fs.find({ start: options.start || HOME, home: HOME, query, readDir: world.readDir, ...(clock ? { now: () => clock.t } : {}), ...(options.cancelled ? { cancelled: options.cancelled } : {}), limits: options.limits }).then((r) => ({ ...r, world }));
};
const names = (r) => r.results.map((e) => e.name);

test('a query is words, lower case, each once; nothing, too many words or too long is no query', () => {
  assert.deepEqual(fs.parseQuery('  Engines  '), ['engines']);
  assert.deepEqual(fs.parseQuery('M1 Garden  RESEARCH m1'), ['m1', 'garden', 'research']);
  assert.equal(fs.parseQuery(''), null);
  assert.equal(fs.parseQuery('   '), null);
  assert.equal(fs.parseQuery(null), null);
  assert.equal(fs.parseQuery(42), null);
  assert.equal(fs.parseQuery('a b c d e f'), null, 'more than ' + fs.MAX_WORDS + ' words');
  assert.equal(fs.parseQuery('a b c d e').length, 5);
  assert.equal(fs.parseQuery('x'.repeat(fs.MAX_QUERY + 1)), null);
  assert.equal(fs.parseQuery('x'.repeat(fs.MAX_QUERY)).length, 1);
  assert.deepEqual(fs.parseQuery('Café'), ['café'], 'a decomposed accent is the composed one, as a Mac\'s disk and a keyboard each spell it');
  assert.equal(fs.fold('Café'), fs.fold('Café'));
});

test('a name has the words at its start (0), at the start of a part (1) or only inside (2); every word must be in it, and the worst word counts', () => {
  assert.equal(fs.tier('engines', ['eng']), 0);
  assert.equal(fs.tier('search-engines', ['eng']), 1);
  assert.equal(fs.tier('my engines', ['eng']), 1);
  assert.equal(fs.tier('a_engines', ['eng']), 1);
  assert.equal(fs.tier('v1.engines', ['eng']), 1);
  assert.equal(fs.tier('reengineered', ['eng']), 2);
  assert.equal(fs.tier('reengineered-engines', ['eng']), 1, 'a later part that starts with the word is the better reading');
  assert.equal(fs.tier('m1-garden-research', ['m1', 'research']), 1, 'the start and a part start: the worse is 1');
  assert.equal(fs.tier('m1-garden-research', ['m1', 'gard']), 1);
  assert.equal(fs.tier('m1company', ['m1', 'comp']), 2, 'a word inside a part is 2');
  assert.equal(fs.tier('engines', ['eng', 'zzz']), -1);
  assert.equal(fs.tier('engines', ['zzz']), -1);
});

test('matches are best first: the word at the start, then at a part, then inside; a folder before a file; the nearer first; the shorter first', async () => {
  const r = await run({
    reengineered: {}, 'search-engines': {}, 'engines.md': 'f', engines: {}, deep: { x: { engines: {} } },
  }, 'engine');
  assert.deepEqual(r.results.map((e) => path.relative(HOME, e.path)), ['engines', 'deep/x/engines', 'engines.md', 'search-engines', 'reengineered'], 'within a tier a folder comes before a file, even a nearer one');
  assert.deepEqual(r.results.map((e) => e.kind), ['dir', 'dir', 'md', 'dir', 'dir']);
  assert.deepEqual(r.results.map((e) => e.where), ['', 'deep/x', '', '', '']);
  assert.equal(r.truncated, false);
  assert.equal(r.partial, false);
});

test('a result is its name, kind, whole path and the folder it is in; nothing else, and a name is never read for its contents', async () => {
  const r = await run({ docs: { 'a.py': 'f', '.env': 'f', 'notes.txt': 'f', 'data.bin': 'f', 'page.html': 'f', 'pic.png': 'f', 'x.md': 'f' }, '.ssh': { 'notes.txt': 'f', 'known.hosts': 'f' } }, '.', {});
  const byName = Object.fromEntries(r.results.map((e) => [path.relative(HOME, e.path), e]));
  assert.deepEqual(Object.keys(byName['docs/a.py']).sort(), ['kind', 'name', 'path', 'where']);
  const kinds = Object.fromEntries(Object.entries(byName).map(([k, v]) => [k, v.kind]));
  assert.equal(kinds['docs/a.py'], 'code');
  assert.equal(kinds['docs/.env'], 'secret', 'a file that may hold secrets is found by its name and says so');
  assert.equal(kinds['.ssh/notes.txt'], 'secret', 'and so is any file in a folder the listing keeps unopened');
  assert.equal(kinds['.ssh/known.hosts'], 'secret');
  assert.equal(kinds['docs/notes.txt'], 'text');
  assert.equal(kinds['docs/data.bin'], 'binary');
  assert.equal(kinds['docs/page.html'], 'html');
  assert.equal(kinds['docs/pic.png'], 'image');
  assert.equal(kinds['docs/x.md'], 'md');
  assert.equal(kinds['.ssh'], 'dir', 'a folder is a folder, whatever it is called');
  assert.equal(byName['docs/a.py'].path, path.join(HOME, 'docs', 'a.py'));
  assert.equal(byName['docs/a.py'].where, 'docs');
});

test('every word must be in the name, in any order and case', async () => {
  const r = await run({ 'm1-garden-research': {}, 'm1-notes': {}, 'garden-research': {}, 'Research-M1-Gardens': {}, xm1research: {}, 'm1-research': {} }, 'RESEARCH m1');
  assert.deepEqual(names(r), ['m1-research', 'm1-garden-research', 'Research-M1-Gardens', 'xm1research'], 'the worst word decides the tier (a word inside a part is last), then the shorter name');
});

test('dot names are found like any other', async () => {
  const r = await run({ '.claude': { '.hidden-notes.md': 'f' }, '.treehouse': {} }, 'hidden');
  assert.deepEqual(r.results.map((e) => path.relative(HOME, e.path)), ['.claude/.hidden-notes.md']);
  const dir = await run({ '.treehouse': {}, 'treehouse-x': {} }, 'treehouse');
  assert.deepEqual(names(dir), ['.treehouse', 'treehouse-x'].sort((a, b) => a.length - b.length || (a < b ? -1 : 1)));
});

test('dependency and cache folders are not entered (and are found by their own name), nor is anything under a link', async () => {
  const r = await run({
    app: { node_modules: { engine: {}, deeper: { engine: {} } }, '.git': { 'engine.md': 'f' }, src: { engine: {} } },
    '.cache': { engine: {} }, '.build': { engine: {} }, DerivedData: { engine: {} }, Pods: { engine: {} },
    linked: '->', 'engine-link': '->', socket: 'socket', 'engine-socket': 'socket',
  }, 'engine');
  assert.deepEqual(r.results.map((e) => path.relative(HOME, e.path)), ['app/src/engine'], 'only the folder outside the skipped ones; a link and a socket are nothing to look at');
  const own = await run({ app: { node_modules: { x: 'f' }, '.git': {} } }, 'node_modules');
  assert.deepEqual(own.results.map((e) => path.relative(HOME, e.path)), ['app/node_modules'], 'a skipped folder is still found by its name');
  for (const name of ['node_modules', 'bower_components', '.git', '.hg', '.svn', '__pycache__', '.venv', '.cache', '.npm', '.cargo', '.rustup', '.gradle', '.m2', '.build', 'deriveddata', 'pods', '.next', '.terraform', '.trash']) {
    assert.ok(fs.SKIP_NAMES.has(name), name + ' is a folder a search does not enter');
  }
  const caps = await run({ x: { NODE_MODULES: { engine: {} }, '.GIT': { engine: {} } } }, 'engine');
  assert.deepEqual(caps.results, [], 'compared in lower case');
});

test('from the home folder, the folders macOS asks permission for and the cloud drives are listed and not entered; a search that starts in one enters it', async () => {
  const spec = { Library: { 'Mobile Documents': { engine: {} } }, Documents: { engine: {} }, Downloads: { engine: {} }, Desktop: { engine: {} }, work: { Documents: { engine: {} }, engine: {} } };
  const home = await run(spec, 'engine');
  assert.deepEqual(home.results.map((e) => path.relative(HOME, e.path)), ['work/engine', 'work/Documents/engine'], 'only what is not behind a permission dialog: a Documents folder deeper down is an ordinary folder');
  const named = await run(spec, 'documents');
  assert.deepEqual(named.results.map((e) => path.relative(HOME, e.path)), ['Documents', 'work/Documents'], 'a protected folder is still found by its name');
  const inside = await run(spec, 'engine', { start: path.join(HOME, 'Documents') });
  assert.deepEqual(inside.results.map((e) => path.relative(HOME, e.path)), ['Documents/engine'], 'the person looking in Documents has been let in');
  const lib = await run(spec, 'engine', { start: path.join(HOME, 'Library') });
  assert.deepEqual(lib.results.map((e) => path.relative(HOME, e.path)), ['Library/Mobile Documents/engine']);
  for (const name of ['library', 'desktop', 'documents', 'downloads', 'movies', 'music', 'pictures', 'public']) assert.ok(fs.HOME_PROTECTED.has(name), name);
});

test('the depth is bounded, and a search that was cut by it says so (partial); one that was not, does not', async () => {
  const spec = { a: { b: { c: { d: { 'engine.md': 'f' } } } }, engine: {} };
  const cut = await run(spec, 'engine', { limits: { maxDepth: 2 } });
  assert.deepEqual(cut.results.map((e) => path.relative(HOME, e.path)), ['engine']);
  assert.equal(cut.partial, true);
  const whole = await run(spec, 'engine', { limits: { maxDepth: 4 } });
  assert.deepEqual(whole.results.map((e) => path.relative(HOME, e.path)), ['engine', 'a/b/c/d/engine.md']);
  assert.equal(whole.partial, false, 'a depth that holds everything (the last folder read has only files) is not a partial search');
  const edge = await run({ a: { b: { engine: {} } } }, 'engine', { limits: { maxDepth: 2 } });
  assert.equal(edge.partial, true, 'a folder at the edge that was not read might hold more');
  assert.equal(fs.LIMITS.maxDepth, 8);
});

test('the number of folders read is bounded: the shallow ones are read first, and the search says it stopped', async () => {
  const spec = { engine: {}, 'a-top': { engine: {} } };
  for (let i = 0; i < 60; i += 1) spec['d' + String(i).padStart(2, '0')] = { inner: { engine: {} } };
  const r = await run(spec, 'engine', { limits: { maxDirs: 10, batch: 4 } });
  assert.equal(r.partial, true);
  assert.ok(r.dirs <= 10 && r.world.calls.length <= 10, 'at most 10 folders were read: ' + r.world.calls.length);
  assert.equal(r.world.calls[0], HOME, 'the folder searched is read first');
  assert.deepEqual(r.results.slice(0, 2).map((e) => path.relative(HOME, e.path)), ['engine', 'a-top/engine'], 'and what was found is sent');
  const exact = await run({ a: { engine: {} }, b: {} }, 'engine', { limits: { maxDirs: 4 } });
  assert.equal(exact.partial, false, 'a tree that fits in the bound is searched whole');
});

test('the time is bounded: a slow disk ends the walk with what it has, and says partial', async () => {
  const clock = { t: 0 };
  const spec = {};
  for (let i = 0; i < 12; i += 1) spec['d' + i] = { engine: {}, more: { engine: {} } };
  const r = await run(spec, 'engine', { clock, slow: 700, limits: { maxMs: 3000, batch: 2 } });
  assert.equal(r.partial, true);
  assert.ok(r.world.calls.length < 1 + 12 + 12, 'it did not read everything: ' + r.world.calls.length);
  assert.ok(r.results.length > 0, 'and it kept what it found');
});

test('matches are bounded: the walk stops at the most it keeps and says there is more; the results sent are the best of them, and at most the results limit', async () => {
  const spec = {};
  for (let i = 0; i < 40; i += 1) spec['engine-' + String(i).padStart(2, '0')] = {};
  const r = await run(spec, 'engine', { limits: { maxResults: 7 } });
  assert.equal(r.results.length, 7);
  assert.equal(r.truncated, true);
  assert.deepEqual(names(r), Array.from({ length: 7 }, (_, i) => 'engine-0' + i));
  const few = await run({ engine: {} }, 'engine', { limits: { maxResults: 7 } });
  assert.equal(few.truncated, false);
  const stopped = await run({ a: Object.fromEntries(Array.from({ length: 30 }, (_, i) => ['engine' + i, {}])), b: { c: { engine: {} } } }, 'engine', { limits: { maxMatches: 10, maxResults: 5 } });
  assert.equal(stopped.truncated, true, 'a walk that stopped at the matches it keeps says there is more');
  assert.equal(stopped.results.length, 5);
  assert.ok(!stopped.results.some((e) => e.where === 'b/c'), 'and did not go on to the deeper folders');
});

test('the walk is deterministic: the order the disk answers in does not change which matches are kept or their order', async () => {
  const names = ['engine-b', 'engine-a', 'engine-c', 'x-engine', 'engine'];
  const forward = Object.fromEntries(names.map((n) => [n, {}]));
  const backward = Object.fromEntries(names.slice().reverse().map((n) => [n, {}]));
  const one = await run(forward, 'engine', { limits: { maxMatches: 3 } });
  const two = await run(backward, 'engine', { limits: { maxMatches: 3 } });
  assert.deepEqual(one.results, two.results);
});

test('a folder that cannot be read is left out and the rest is searched; a request that was given up stops the walk', async () => {
  const world = tree({ a: { engine: {} }, b: { engine: {} } });
  const read = async (dir) => (dir === path.join(HOME, 'a') ? null : world.readDir(dir));
  const r = await fs.find({ start: HOME, home: HOME, query: 'engine', readDir: read });
  assert.deepEqual(r.results.map((e) => path.relative(HOME, e.path)), ['b/engine']);
  assert.equal(r.partial, false, 'a folder that is not readable is not a bound being reached');
  let asked = 0;
  const gone = await fs.find({ start: HOME, home: HOME, query: 'engine', readDir: world.readDir, cancelled: () => { asked += 1; return asked > 1; }, limits: { batch: 1 } });
  assert.equal(gone.stopped, true);
  assert.ok(world.calls.length < 5, 'it stopped after the first folders');
});

test('folders are read a batch at a time, not all at once', async () => {
  const spec = {};
  for (let i = 0; i < 40; i += 1) spec['d' + i] = { engine: {} };
  const r = await run(spec, 'engine', { limits: { batch: 6 } });
  assert.ok(r.world.most() <= 6, 'at most 6 reads in flight: ' + r.world.most());
  assert.equal(r.results.length, 40);
});

test('a search with nothing to look for is refused', async () => {
  await assert.rejects(fs.find({ start: HOME, home: HOME, query: '  ', readDir: async () => [] }), /words/);
});
