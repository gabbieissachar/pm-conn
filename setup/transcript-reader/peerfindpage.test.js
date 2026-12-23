'use strict';

// The page's "All conversations" asking other machines, run against stand-ins: what is asked and when, what is listed, and what picking a far match does. Run from the repo root:
//   node --test setup/transcript-reader/peerfindpage.test.js
// searchHits, askFar, farHits, farNote, openFarHit, refreshSearch and chooseHit are cut out of template.html and run with the page's own find.js, markdown.js, steps.js and machines.js.
// Nothing is served, and the fixtures hold only invented words.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const read = (name) => fs.readFileSync(path.join(__dirname, 'prototype', name), 'utf8');
const page = read('template.html');

function pageFunction(name, async = false) {
  const head = (async ? 'async function ' : 'function ') + name + '(';
  const at = page.indexOf(head);
  assert.ok(at >= 0, 'the page has ' + name);
  return page.slice(at, page.indexOf('\n  }\n', at) + 4);
}
const pageLine = (name) => {
  const at = page.indexOf(`\n  const ${name} = `);
  assert.ok(at >= 0, 'the page has ' + name);
  return page.slice(at, page.indexOf('\n', at + 1));
};
const plainData = (value) => JSON.parse(JSON.stringify(value));
const settle = () => new Promise((resolve) => setImmediate(resolve));

const turn = (uid, input, reply, at) => ({ source: 'captain', kind: 'message', label: 'You', uid, input, reply, at, reply_at: at, narration: [], folded: false, verdict: 'no-action' });
const farHit = (conv, key, at) => ({ conv, key, who: 'reply', label: 'Reply', at, pieces: [{ text: 'the ', hit: false }, { text: 'zebra', hit: true }], before: false, after: false, count: 1 });

// The page with a session of this machine (loaded), one of sigma-1 not yet loaded, and one of sigma-1 loaded already.
function pageLoad({ mode = 'live', machinesBlock = null } = {}) {
  const world = { asked: [], askers: [], timers: new Map(), shown: [], toasts: [], answer: null, objects: { unloaded: [turn('f1', 'go', 'the zebra is here', 200)] } };
  const context = {
    MODE: mode, window: {},
    setTimeout: (fn) => { const id = world.timers.size + 1; world.timers.set(id, fn); return id; }, clearTimeout: (id) => world.timers.delete(id),
    live: { peerFind: (q, who, asker) => { world.asked.push([q, who]); world.askers.push(asker); return world.answer(q, who); } },
    hosted: { conversation: async (session) => { session.exchanges = world.objects[session.id]; return session; } },
    toast: (text) => world.toasts.push(text), hideToast: () => {},
    paintSearch: () => {}, paintHighlights: () => {}, saveSearch: () => {}, nearestHit: () => undefined, showHit: (hit) => world.shown.push(hit),
    state: { session: 0 },
    data: {
      machines: machinesBlock || [{ id: 'mac', label: 'The Mac', self: true, status: 'up' }, { id: 'sigma', label: 'sigma-1', status: 'up' }],
      sessions: [
        { id: 'mine', exchanges: [turn('m1', 'go', 'a zebra on this machine', 100)] },
        { id: 'unloaded', ids: ['unloaded'], machine: 'sigma', exchanges: null },
        { id: 'opened', ids: ['opened'], machine: 'sigma', exchanges: [turn('o1', 'go', 'the zebra already open', 300)] },
      ],
    },
  };
  vm.createContext(context);
  const run = (source) => vm.runInContext(source, context);
  for (const file of ['vendor/markdown-it.min.js', 'markdown.js', 'steps.js']) run(read(file));
  run(read('find.js'));
  run(read('machines.js'));
  run('var look = { open: true, q: "", scope: "all", who: "any", current: null, hits: [], terms: [], list: true };');
  for (const name of ['convIndex']) run(pageLine(name).replace('const ', 'var '));
  run(pageLine('farAsk').replace('const ', 'var '));
  for (const name of ['searchHits', 'askFar', 'farHits', 'farNote', 'refreshSearch', 'chooseHit']) run(pageFunction(name));
  run(pageFunction('openFarHit', true));
  world.run = run;
  world.context = context;
  world.type = (q) => { context.look.q = q; context.look.current = null; run('refreshSearch()'); };
  world.wait = async () => { for (const [id, fn] of [...world.timers]) { world.timers.delete(id); fn(); } await settle(); await settle(); };
  world.listed = () => plainData(context.look.hits.map((h) => [h.conv, h.key, Boolean(h.far)]));
  world.note = () => run('farNote()');
  return world;
}
const sigma = (hits, extra = {}) => ({ machines: [{ id: 'sigma', label: 'sigma-1', status: 'ok', searched: 2, total: 2, partial: false, more: false, hits, ...extra }] });

test('what this page holds is listed at once, then sigma-1 is asked once and its matches join, newest first, for conversations not loaded only', async () => {
  const world = pageLoad();
  world.answer = async () => sigma([farHit('unloaded', 'f1:reply', 200), farHit('opened', 'o1:reply', 300), farHit('gone', 'g1:reply', 999)]);
  world.type('zebra');
  assert.deepEqual(world.listed(), [['opened', 'o1:reply', false], ['mine', 'm1:reply', false]]);
  assert.equal(world.note(), ' Asking the other machines…');
  world.run('refreshSearch()');   // a rebuild of the page asks nothing again
  await world.wait();
  assert.deepEqual(world.asked, [['zebra', 'any']]);
  assert.deepEqual(world.listed(), [['opened', 'o1:reply', false], ['unloaded', 'f1:reply', true], ['mine', 'm1:reply', false]]);
  assert.equal(world.note(), ' sigma-1 searched its 2 conversations.');
});

test('a late answer to words that changed is dropped, and a closed search drops the one on its way', async () => {
  const world = pageLoad();
  const held = [];
  world.answer = () => new Promise((resolve) => held.push(resolve));
  world.type('zebra');
  await world.wait();
  world.type('zebra on');
  await world.wait();
  held[0](sigma([farHit('unloaded', 'f1:reply', 200)]));
  await settle();
  assert.deepEqual(world.listed(), [['mine', 'm1:reply', false]]);
  world.context.look.open = false;
  world.run('askFar()');
  held[1](sigma([farHit('unloaded', 'f1:reply', 200)]));
  await settle();
  assert.equal(world.run('farHits().length'), 0);
  assert.equal(world.note(), '');
});

test('nothing is asked where there is no other machine, on the copy a device keeps, or for a search of one conversation', async () => {
  const cases = [{ machinesBlock: [] }, { mode: 'hosted' }];
  for (const options of cases) {
    const world = pageLoad(options);
    world.answer = async () => sigma([]);
    world.type('zebra');
    await world.wait();
    assert.deepEqual(world.asked, [], JSON.stringify(options));
    assert.equal(world.note(), '');
  }
  const world = pageLoad();
  world.context.look.scope = 'here';
  world.type('zebra');
  await world.wait();
  assert.deepEqual(world.asked, []);
});

test('a machine that changes state is asked again, and a reader that cannot ask is said', async () => {
  const world = pageLoad();
  world.answer = async () => ({ machines: [{ id: 'sigma', label: 'sigma-1', status: 'down', hits: [] }] });
  world.type('zebra');
  await world.wait();
  assert.equal(world.note(), ' sigma-1 is not reachable, so only what is loaded here is searched.');
  world.context.data.machines[1].status = 'down';
  world.answer = async () => { throw new Error('no reader'); };
  world.run('refreshSearch()');
  await world.wait();
  assert.equal(world.asked.length, 2);
  assert.equal(world.note(), ' The other machines could not be asked.');
});

test('picking a far match loads its conversation and goes to it; one that is no longer there is said', async () => {
  const world = pageLoad();
  world.answer = async () => sigma([farHit('unloaded', 'f1:reply', 200)]);
  world.type('zebra');
  await world.wait();
  world.run('chooseHit(look.hits.find(h => h.far))');
  await settle();
  assert.deepEqual(plainData(world.shown.map((h) => [h.conv, h.key, Boolean(h.far), h.field.i])), [['unloaded', 'f1:reply', false, 0]]);
  const other = pageLoad();
  other.objects.unloaded = [turn('f9', 'go', 'nothing of it now', 200)];
  other.answer = async () => sigma([farHit('unloaded', 'f1:reply', 200)]);
  other.type('zebra');
  await other.wait();
  other.run('chooseHit(look.hits.find(h => h.far))');
  await settle();
  assert.deepEqual(other.shown, []);
  assert.equal(other.toasts.at(-1), 'That match is no longer in the conversation.');
});

test('a build that lands while a picked far match loads does not lose the match: the conversation the list holds now is loaded', async () => {
  const world = pageLoad();
  world.answer = async () => sigma([farHit('unloaded', 'f1:reply', 200)]);
  world.type('zebra');
  await world.wait();
  const load = world.context.hosted.conversation;
  let loads = 0;
  world.context.hosted.conversation = async (session) => {
    if (!loads++) world.context.data.sessions = world.context.data.sessions.map((s) => (s.id === 'unloaded' ? { ...s, exchanges: null } : s));   // the refresh, during the load
    return load(session);
  };
  world.run('chooseHit(look.hits.find(h => h.far))');
  await settle();
  assert.deepEqual(plainData(world.shown.map((h) => [h.conv, h.key, Boolean(h.far)])), [['unloaded', 'f1:reply', false]]);
  assert.equal(loads, 2);
  assert.ok(!world.toasts.includes('That match is no longer in the conversation.'));
});

test('a page sends the same name for itself with every ask, and another page sends another', async () => {
  const pages = [pageLoad(), pageLoad()];
  for (const world of pages) {
    world.answer = async () => sigma([]);
    world.type('zebra');
    await world.wait();
    world.type('zebra crossing');
    await world.wait();
  }
  const [first, second] = pages.map((world) => world.askers);
  assert.match(first[0], /^[0-9a-z]{6,32}$/);
  assert.equal(first[0], first[1]);
  assert.notEqual(first[0], second[0]);
});

test('each machine\'s note says what was and was not searched', () => {
  const world = pageLoad();
  const note = (m) => world.run(`machines.findNote(${JSON.stringify({ id: 'sigma', label: 'sigma-1', ...m })})`);
  assert.equal(note({ status: 'ok', total: 1, searched: 1 }), 'sigma-1 searched its 1 conversation.');
  assert.equal(note({ status: 'ok', total: 40, searched: 12, partial: true }), 'sigma-1 searched 12 of its 40 conversations: add a word to narrow.');
  assert.equal(note({ status: 'ok', total: 40, searched: 40, more: true }), 'sigma-1 searched its 40 conversations and has more matches than are listed: add a word to narrow.');
  assert.equal(note({ status: 'old' }), 'sigma-1\'s copy of the node is older than this one and cannot be searched: copy it again.');
  assert.equal(note({ status: 'failed' }), 'sigma-1 did not answer the search.');
});
