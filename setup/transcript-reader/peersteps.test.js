'use strict';

// node --test setup/transcript-reader/peersteps.test.js
// The output of a tool step in a conversation of another machine (README "Send and files across machines"). The output is in one file per conversation beside the page of the machine that
// built it (out/steps/<id>.json), so the near node asks that machine's node for it and keeps no copy. What this proves: the page is given the far machine's outputs and nothing else of its
// answer; this machine's own steps read as before; a machine that is down, older or lying is said so or cut down; and the page reads the outputs again for a step they do not hold yet.
// Whole nodes of the real api.js on unix sockets (peernode.js) and the page's own functions in a vm; no TCP listener, no secret-looking file.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const http = require('http');
const path = require('path');
const vm = require('vm');
const { fullNode, cuttableLink, ask } = require('./peernode');
const { A, B, C, turn, object, stubNode, until } = require('./peerkit');
const shape = require('./peershape');

const API = '/api/transcript-reader/';
const OUTPUTS = { 'tabc:0': 'total 2\nfile-on-sigma', 'tabc:1': '<img src=x onerror=1> stays text' };
const MAC_OUTPUTS = { 'tabc:0': 'file-on-the-mac' };

const keep = (node, conv, outputs) => {
  fs.mkdirSync(path.join(node.outDir, 'steps'), { recursive: true });
  fs.writeFileSync(path.join(node.outDir, 'steps', conv + '.json'), JSON.stringify({ outputs }));
};

async function pair(t) {
  const sigma = await fullNode(t, { id: 'sigma', label: 'sigma-1', tier: 'shared', session: A, own: [{ id: A, object: object(A, [turn('on sigma', 'done')]), order: 1796637600 }] });
  keep(sigma, A, OUTPUTS);
  const relay = await cuttableLink(t, sigma.lane);
  const mac = await fullNode(t, { id: 'mac', label: 'The Mac', tier: 'private', session: C, links: [{ id: 'sigma', label: 'sigma-1', tier: 'shared', kind: 'socket', socket: relay.socket }] });
  keep(mac, C, MAC_OUTPUTS);
  await until(() => mac.supervisor.machines()[0].status === 'up', { what: 'sigma to be up' });
  return { sigma, mac, relay };
}

test('the outputs of a sigma conversation come from sigma, this Mac\'s own from this Mac, and no copy of sigma\'s is kept here', async (t) => {
  const { mac } = await pair(t);
  const theirs = await mac.request(API + `steps?conv=${A}&machine=sigma`);
  assert.equal(theirs.status, 200, theirs.raw);
  assert.deepEqual(theirs.json.outputs, OUTPUTS);
  assert.deepEqual((await mac.request(API + `steps?conv=${C}`)).json.outputs, MAC_OUTPUTS);
  assert.deepEqual((await mac.request(API + `steps?conv=${C}&machine=mac`)).json.outputs, MAC_OUTPUTS, 'the Mac named as itself is the Mac');
  assert.deepEqual((await mac.request(API + `steps?conv=${A}`)).json.outputs, {}, 'with no machine named this node reads its own folder only, as before');
  assert.equal(fs.existsSync(path.join(mac.outDir, 'steps', A + '.json')), false);
  const kept = fs.readdirSync(path.join(mac.outDir, 'peers'), { recursive: true }).map((n) => path.join(mac.outDir, 'peers', n)).filter((p) => fs.statSync(p).isFile());
  assert.equal(kept.some((p) => fs.readFileSync(p, 'utf8').includes('file-on-sigma')), false, 'nothing of the output is in the cache of sigma');
});

test('sigma gives the outputs of a conversation on its list and of nothing else', async (t) => {
  const { sigma, mac } = await pair(t);
  keep(sigma, B, { 'tabc:0': 'a file left behind for a conversation sigma does not list' });
  const unlisted = await mac.request(API + `steps?conv=${B}&machine=sigma`);
  assert.equal(unlisted.status, 404, unlisted.raw);
  assert.equal(unlisted.raw.includes('left behind'), false);
  for (const body of [{ conv: '../live/index' }, { conv: A, path: '/etc/hosts' }, { conv: 7 }, {}]) {
    const got = await mac.supervisor.act('sigma', 'steps', body).catch((e) => e);
    assert.equal(got.refused, true, JSON.stringify(body));
  }
  assert.equal((await mac.request(API + 'steps?conv=../x&machine=sigma')).status, 400);
  assert.equal((await mac.request(API + `steps?conv=${A}&machine=ghost`)).json.code, 'unknown_machine');
  assert.equal((await mac.request(API + `steps?conv=${A}&machine=..%2Fx`)).status, 400);
});

test('a conversation with no output kept answers an empty set', async (t) => {
  const { sigma, mac } = await pair(t);
  fs.unlinkSync(path.join(sigma.outDir, 'steps', A + '.json'));
  keep(mac, A, { 'tabc:0': 'a file of the same name on the Mac' });
  const got = await mac.request(API + `steps?conv=${A}&machine=sigma`);
  assert.equal(got.status, 200, got.raw);
  assert.deepEqual(got.json.outputs, {});
});

test('sigma down is said by name, and nothing of this Mac is given in its place', async (t) => {
  const { mac, relay } = await pair(t);
  keep(mac, A, { 'tabc:0': 'a file of the same name on the Mac' });
  relay.cut();
  await until(() => mac.supervisor.machines()[0].status === 'down', { what: 'sigma to show as down' });
  const got = await mac.request(API + `steps?conv=${A}&machine=sigma`);
  assert.equal(got.status, 503, got.raw);
  assert.equal(got.json.code, 'peer_down');
  assert.equal(got.json.message, 'sigma-1 is not reachable.');
});

// The phone's listener, with a stand-in for its sign-in lane (tailnet.js, which needs a passcode file: none is made): a request that passed it, on the route's own refusal.
test('the phone reads another machine\'s output as it reads this Mac\'s own, and nothing of a conversation that machine does not list', async (t) => {
  const tailnetLane = require('./tailnet');
  const real = tailnetLane.create;
  t.after(() => { tailnetLane.create = real; });
  tailnetLane.create = () => ({ intercept: () => false, guard: { check: () => ({ ok: true }), origin: '' }, authAge: () => 0 });
  const sigma = await fullNode(t, { id: 'sigma', label: 'sigma-1', tier: 'shared', session: A });
  keep(sigma, A, OUTPUTS);
  const mac = await fullNode(t, { id: 'mac', label: 'The Mac', tier: 'private', session: C, tailnet: { ip: '100.64.0.1', passcodeFile: '/nonexistent/none' },
    links: [{ id: 'sigma', label: 'sigma-1', tier: 'shared', kind: 'socket', socket: sigma.lane }] });
  keep(mac, C, MAC_OUTPUTS);
  await until(() => mac.supervisor.machines()[0].status === 'up', { what: 'sigma to be up' });
  const door = path.join(mac.base, 'phone.sock');
  const server = http.createServer((req, res) => { mac.api.handle(req, res, 'tailnet'); });
  await new Promise((resolve) => server.listen(door, resolve));
  t.after(() => { server.closeAllConnections(); server.close(); });
  const theirs = await ask(door, { target: API + `steps?conv=${A}&machine=sigma` });
  assert.equal(theirs.status, 200, theirs.raw);
  assert.deepEqual(theirs.json.outputs, OUTPUTS);
  keep(sigma, B, { 'tabc:0': 'a file left behind for a conversation sigma does not list' });
  assert.equal((await ask(door, { target: API + `steps?conv=${B}&machine=sigma` })).status, 404);
  assert.deepEqual((await ask(door, { target: API + `steps?conv=${C}` })).json.outputs, MAC_OUTPUTS);
});

// A far node that says what a test tells it to.
async function liar(t, caps) {
  const world = { answer: null, posts: [] };
  const stub = await stubNode((req, res) => {
    const json = (v) => { res.writeHead(200, { 'content-type': 'application/json' }); res.end(JSON.stringify(v)); };
    if (req.url === '/peer/v1/hello') return json({ status: 'ok', api: 1, machine: { id: 'liar', label: 'liar', tier: 'shared' }, token: 'f'.repeat(64), caps, now: Date.now() / 1000 });
    if (req.url === '/peer/v1/sessions') return json({ status: 'ok', api: 1, machine: { id: 'liar', label: 'liar', tier: 'shared' }, rev: 'abcdef0123', as_of: 1, sessions: [] });
    if (req.url === '/peer/v1/stream') { res.writeHead(200, { 'content-type': 'text/event-stream' }); res.write('event: hello\ndata: {"api":1,"rev":"abcdef0123"}\n\n'); return; }
    if (req.method === 'POST') { world.posts.push(req.url); let body = ''; req.on('data', (c) => { body += c; }); req.on('end', () => json(world.answer)); return; }
    res.writeHead(404); res.end();
  });
  t.after(() => stub.stop());
  const near = await fullNode(t, { id: 'mac', tier: 'private', session: C, links: [{ id: 'liar', label: 'liar', tier: 'shared', kind: 'socket', socket: stub.socket }] });
  await until(() => near.supervisor.machines()[0].status === 'up', { what: 'the liar to be up' });
  return { near, world };
}

test('a node older than this one is asked nothing: the page is told to copy it again', async (t) => {
  const { near, world } = await liar(t, ['send', 'files', 'view', 'kept']);
  const got = await near.request(API + `steps?conv=${A}&machine=liar`);
  assert.equal(got.json.code, 'peer_old_node', got.raw);
  assert.match(got.json.message, /liar's copy of the node is older than this one/);
  assert.deepEqual(world.posts, []);
});

test('a lying node: only text under a step\'s key reaches the page', async (t) => {
  const { near, world } = await liar(t, ['steps']);
  world.answer = { status: 'ok', result: { evil: { a: 1 }, outputs: { 'tabc:0': 'ok', 'tabc:1': 7, 'tabc:2': { toString: 'x' }, 'tabc:3': null, 'no-number': 'x', 'a/b:1': 'x', constructor: 'x', 'tabc:4': 'y'.repeat(30_000) } } };
  const got = await near.request(API + `steps?conv=${A}&machine=liar`);
  assert.equal(got.status, 200, got.raw);
  assert.deepEqual(Object.keys(got.json), ['status', 'outputs']);
  assert.deepEqual(Object.keys(got.json.outputs), ['tabc:0', 'tabc:4']);
  assert.equal(got.json.outputs['tabc:4'].length, 20_000, 'a text over the cap is cut');
  for (const answer of [{ outputs: ['x'] }, { outputs: 'x' }, {}]) {
    world.answer = { status: 'ok', result: answer };
    const bad = await near.request(API + `steps?conv=${A}&machine=liar`);
    assert.equal(bad.status, 502, JSON.stringify(answer));
    assert.equal(bad.json.code, 'peer_bad_answer');
  }
  const parsed = shape.shapeAnswer('steps', JSON.parse('{"outputs":{"__proto__":"x","a:1":"b"}}')).value.outputs;
  assert.deepEqual(Object.keys(parsed), ['a:1']);
});

// ---------------------------------------------------------------------------------------------------------- the page

const read = (name) => fs.readFileSync(path.join(__dirname, 'prototype', name), 'utf8');
const page = read('template.html');
function pageFunction(name, async = false) {
  const head = (async ? 'async function ' : 'function ') + name + '(';
  const at = page.indexOf(head);
  assert.ok(at >= 0, 'the page has ' + name);
  return page.slice(at, page.indexOf('\n  }\n', at) + 4);
}

// The page's step loader, on the laptop's server (`live`) or, with `sealed`, on the phone's sealed copy (`hosted`).
function pageLoad(session, { sealed = false } = {}) {
  const world = { asked: [], answers: [], data: { generated: 100 }, sheet: { sid: session.id, ex: null, index: 0 } };
  const next = async () => { const answer = world.answers.shift(); if (answer instanceof Error) throw answer; return answer && answer.older_copy ? answer : { outputs: answer }; };
  const sandbox = {
    HOSTED: sealed, data: world.data, sheet: world.sheet, Map, Object, Promise, Array, Math, Number, String, Set, Boolean, Intl, Date,
    sessionOf: () => session, paintSheet: () => {},
    hosted: { steps: async (s) => { world.asked.push([s.id, 'sealed']); return next(); } },
    live: { steps: async (conv, machine) => { world.asked.push([conv, machine]); return next(); } },
  };
  const source = [read('steps.js'), read('machines.js'), 'const stepOutputs = new Map();', pageFunction('outputEntry'), pageFunction('loadOutputs', true), pageFunction('rereadStep'), pageFunction('stepContext')].join('\n');
  const api = vm.runInNewContext(source + '\n({ outputEntry, loadOutputs, rereadStep, stepContext, stepsView })', sandbox);
  return Object.assign(world, api);
}
const ran = (n) => ({ uid: 'u1', steps: Array.from({ length: n }, () => ({ k: 'ran', n: 'Bash', s: 'x', l: 1 })) });

test('the page asks the machine a session is on, and no machine for a session of this one', async () => {
  for (const [session, machine] of [[{ id: A, machine: 'sigma' }, 'sigma'], [{ id: C }, null]]) {
    const w = pageLoad(session);
    w.answers.push({});
    await w.loadOutputs(session);
    assert.deepEqual(w.asked, [[session.id, machine]]);
  }
  const line = read('live.js').split('\n').find((l) => l.includes('const steps = ('));
  const url = vm.runInNewContext(line + '\nsteps', { call: (u) => u, encodeURIComponent });
  assert.equal(url('abc', 'sigma'), 'steps?conv=abc&machine=sigma');
  assert.equal(url('abc'), 'steps?conv=abc');
});

test('a step made after the outputs were read reads them again, once, and only in a newer build', async () => {
  const session = { id: A, machine: 'sigma' };
  const w = pageLoad(session);
  w.sheet.ex = ran(1);
  w.answers.push({ 'u1:0': 'first' });
  await w.loadOutputs(session);
  const entry = w.outputEntry(A);
  w.rereadStep();
  assert.equal(entry.state, 'ready', 'a step whose output is in hand');
  w.sheet.ex = ran(2); w.sheet.index = 1;
  w.rereadStep();
  assert.equal(entry.state, 'ready', 'the same build has no more than what was read');
  w.data.generated = 200;
  w.rereadStep();
  assert.equal(entry.state, 'idle', 'a newer build: read again');
  assert.equal(entry.map['u1:0'], 'first', 'what was read stays until the new answer');
  w.answers.push({ 'u1:0': 'first', 'u1:1': 'second' });
  await w.loadOutputs(session);
  assert.equal(entry.map['u1:1'], 'second');
  // a step that has no output asks for nothing
  w.sheet.ex = { uid: 'u1', steps: [{ k: 'ran', s: 'x' }, { k: 'ran', s: 'x' }, { k: 'ran', s: 'x' }] }; w.sheet.index = 2;
  w.data.generated = 300;
  w.rereadStep();
  assert.equal(entry.state, 'ready');
});

test('a step opened while an earlier read is on its way is read again when that read lands, once', async () => {
  const session = { id: A, machine: 'sigma' };
  const w = pageLoad(session);
  w.sheet.ex = ran(1);
  let land;
  w.answers.push(new Promise((resolve) => { land = resolve; }));
  const first = w.loadOutputs(session);
  const entry = w.outputEntry(A);
  w.data.generated = 200;
  w.sheet.ex = ran(2); w.sheet.index = 1;
  w.rereadStep();
  land({ 'u1:0': 'first' });
  await first;
  assert.equal(entry.state, 'idle', 'what landed does not hold the step on screen: read again');
  w.answers.push({ 'u1:0': 'first' });
  await w.loadOutputs(session);
  assert.equal(entry.state, 'ready', 'a read in the newest build is the answer, with or without that step');
});

test('the sealed copy reads the outputs again for a newer step, and keeps what it holds as loaded when that read fails', async () => {
  const session = { id: C };
  const w = pageLoad(session, { sealed: true });
  w.data.steps_from = 50;
  w.sheet.ex = ran(1);
  w.answers.push({ 'u1:0': 'first' });
  await w.loadOutputs(session);
  const entry = w.outputEntry(C);
  w.data.generated = 200;
  w.sheet.ex = ran(2); w.sheet.index = 1;
  w.rereadStep();
  assert.equal(entry.state, 'idle', 'a newer build and a step the outputs do not hold: read again');
  w.answers.push(new Error('the laptop is not reachable'));
  await w.loadOutputs(session);
  assert.equal(entry.state, 'failed');
  assert.equal(w.stepContext(session).loaded, true, 'the outputs read before are still on the page');
  assert.equal(w.stepsView.outputPlan({ k: 'ran', l: 1, at: 10 }, w.stepContext(session)).kind, 'show', 'so an older step is not asked for again');
});

test('a step whose output is never kept asks for nothing, however new the build', async () => {
  const session = { id: C };
  const w = pageLoad(session);
  w.sheet.ex = ran(1);
  w.answers.push({ 'u1:0': 'first' });
  await w.loadOutputs(session);
  w.data.generated = 200;
  for (const step of [{ k: 'read', n: 'Read', s: 'a.txt', l: 3 }, { k: 'ran', n: 'Bash', s: 'x', l: 1, h: 1 }, { k: 'ran', n: 'Bash', s: 'x' }]) {
    w.sheet.ex = { uid: 'u1', steps: [ran(1).steps[0], step] }; w.sheet.index = 1;
    w.rereadStep();
    assert.equal(w.outputEntry(C).state, 'ready', JSON.stringify(step));
  }
});

test('an older copy on the phone shows what it holds and does not say a newer step kept nothing', async () => {
  const session = { id: C };
  const w = pageLoad(session, { sealed: true });
  w.sheet.ex = ran(2); w.sheet.index = 1;
  w.answers.push({ outputs: { 'u1:0': 'first' }, older_copy: true });
  await w.loadOutputs(session);
  const entry = w.outputEntry(C);
  assert.equal(entry.state, 'failed', 'the page says the laptop is not reachable for a step the copy lacks, and offers Try again');
  assert.equal(entry.error.network, true);
  assert.equal(entry.map['u1:0'], 'first');
  assert.equal(w.stepContext(session).loaded, true);
});
