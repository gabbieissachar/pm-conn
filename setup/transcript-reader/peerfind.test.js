'use strict';

// node --test setup/transcript-reader/peerfind.test.js
// The search of another machine's conversations (peerfind.js, peershape.js, api.js peer-find; README "Send and files across machines"): the machine that holds them searches them and sends the
// words around each match, never a conversation. The first tests run the search over a folder of made-up objects; the rest run two whole nodes of the real api.js on unix sockets
// (peernode.js), no TCP listener, no secret-looking file.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const peerfind = require('./peerfind');
const { fullNode, cuttableLink } = require('./peernode');
const { A, B, C, tmp, turn, object, writeLive, stubNode, until } = require('./peerkit');

const API = '/api/transcript-reader/';
const LIVE = '/setup/transcript-reader/out/live/';
const words = (hit) => hit.pieces.map((p) => p.text).join('');
const marked = (hit) => hit.pieces.filter((p) => p.hit).map((p) => p.text);

function searcher(conversations, options = {}) {
  const outDir = path.join(tmp('find-'), 'out');
  writeLive(outDir, conversations);
  return { outDir, find: peerfind.create({ outDir, ...options }) };
}
const conv = (id, turns, order) => ({ id, object: object(id, turns), order });

test('a match says where it is and the words around it, and nothing else of the conversation leaves', async () => {
  const reply = `${'filler '.repeat(60)}the **zebra** crossed ${'more '.repeat(60)}unrelatedsecretword`;
  const { find } = searcher([conv(A, [turn('where is it', reply)], 100), conv(B, [turn('nothing', 'at all')], 50)]);
  const answer = await find.search({ q: 'zebra crossed' });
  assert.deepEqual({ searched: answer.searched, total: answer.total, partial: answer.partial, more: answer.more }, { searched: 2, total: 2, partial: false, more: false });
  assert.equal(answer.hits.length, 1);
  const [hit] = answer.hits;
  assert.equal(hit.conv, A);
  assert.match(hit.key, /^t[0-9a-f]{16}:reply$/);
  assert.equal(hit.who, 'reply');
  assert.equal(hit.count, 2, 'two words, once each');
  assert.deepEqual(marked(hit), ['zebra', 'crossed']);
  assert.equal(hit.before && hit.after, true);
  assert.ok(words(hit).length <= 200, words(hit).length);
  assert.doesNotMatch(JSON.stringify(answer), /unrelatedsecretword|where is it/);
});

test('it matches as the page does: every word in one part, a phrase together, whose words, and markers inside a word', async () => {
  const { find } = searcher([conv(A, [turn('alpha in the question', 'beta in the reply'), turn('second', 'the **frob**nicate step and a `code_name` here')], 100)]);
  const count = async (body) => (await find.search(body)).hits.length;
  assert.equal(await count({ q: 'alpha beta' }), 0, 'two parts, not one');
  assert.equal(await count({ q: '"in the reply"' }), 1);
  assert.equal(await count({ q: '"reply the in"' }), 0);
  assert.equal(await count({ q: 'alpha', who: 'you' }), 1);
  assert.equal(await count({ q: 'alpha', who: 'replies' }), 0);
  assert.equal(await count({ q: 'frobnicate' }), 1, 'the page shows one word');
  assert.equal(await count({ q: 'code_name' }), 1);
  assert.equal(await count({ q: 'BETA' }), 1);
});

test('the newest conversation is looked at first, and an answer is held to its limits and says there is more', async () => {
  const many = (word) => Array.from({ length: 30 }, (_, i) => turn(`${word} ${i}`, 'ok', 1796637600 + i));
  const ids = Array.from({ length: 7 }, (_, i) => `${i}${i}${i}${i}${i}${i}${i}${i}-1111-4111-8111-111111111111`);
  const { find } = searcher(ids.map((id, i) => conv(id, many('needle'), 100 + i)));
  const answer = await find.search({ q: 'needle' });
  assert.equal(answer.hits.length, peerfind.MAX_HITS);
  assert.equal(answer.hits.filter((h) => h.conv === ids[6]).length, peerfind.MAX_HITS_EACH);
  assert.equal(answer.hits[0].conv, ids[6]);
  assert.equal(answer.more, true);
  assert.equal(answer.partial, true, 'two conversations were not reached');
  assert.equal(answer.searched, 5);
  assert.equal(answer.total, 7);
});

test('a search out of time stops with what it has, and a newer search stops the one before it', async () => {
  let clock = 0;
  const conversations = [conv(A, [turn('needle one', 'ok')], 300), conv(B, [turn('needle two', 'ok')], 200), conv(C, [turn('needle three', 'ok')], 100)];
  const slow = searcher(conversations, { budgetMs: 1000, now: () => (clock += 5000) });
  const out = await slow.find.search({ q: 'needle' });
  assert.deepEqual([out.searched, out.total, out.partial, out.hits.length], [1, 3, true, 1]);
  const { find } = searcher(conversations);
  const [first, second] = await Promise.all([find.search({ q: 'needle', asker: 'pageone' }), find.search({ q: 'needle two', asker: 'pageone' })]);
  assert.equal(first.partial, true);
  assert.ok(first.searched < 3, String(first.searched));
  assert.deepEqual([second.partial, second.hits.map((h) => h.conv)], [false, [B]]);
  // Another page, or another linked machine, asking meanwhile cuts nothing short.
  const both = await Promise.all([find.search({ q: 'needle', asker: 'pageone' }), find.search({ q: 'needle', asker: 'pagetwo' })]);
  assert.deepEqual(both.map((a) => [a.partial, a.hits.length]), [[false, 3], [false, 3]]);
  await assert.rejects(find.search({ q: 'needle', asker: 'x'.repeat(33) }), { status: 400 });
  await assert.rejects(find.search({ q: 'needle', asker: ['pageone'] }), { status: 400 });
});

test('a file that cannot be read is counted as not looked at, a node with nothing built has nothing, and a bad question is refused', async () => {
  const { outDir, find } = searcher([conv(A, [turn('needle', 'ok')], 200), conv(B, [turn('needle', 'ok')], 100)]);
  fs.writeFileSync(path.join(outDir, 'live', 's', `${A}.json`), '{"id":"' + A + '","exchanges":[{"input":"needle"');   // half written
  const answer = await find.search({ q: 'needle' });
  assert.deepEqual(answer.hits.map((h) => h.conv), [B]);
  fs.unlinkSync(path.join(outDir, 'live', 's', `${A}.json`));
  assert.equal((await find.search({ q: 'needle' })).partial, true);
  assert.deepEqual(await peerfind.create({ outDir: tmp('empty-') }).search({ q: 'needle' }), { searched: 0, total: 0, partial: false, more: false, hits: [] });
  for (const body of [{ q: 'a' }, { q: 7 }, { q: 'x'.repeat(201) }, {}, { q: 'ab', who: 'everyone' }, { q: 'ab', path: '/etc' }]) {
    await assert.rejects(find.search(body), { status: 400, code: 'bad_request' }, JSON.stringify(body));
  }
});

async function pair(t, { sigmaTurns = [turn('the sigma question', 'the zebra lives on sigma')], phone = null, env = {} } = {}) {
  const sigma = await fullNode(t, { id: 'sigma', label: 'sigma-1', tier: 'shared', session: A, own: [{ id: A, object: object(A, sigmaTurns), order: 1796637600 }] });
  const relay = await cuttableLink(t, sigma.lane);
  const mac = await fullNode(t, { id: 'mac', label: 'The Mac', tier: 'private', session: C, phone, env, own: [{ id: C, object: object(C, [turn('mine', 'a zebra on the mac')]), order: 1796637500 }],
    links: [{ id: 'sigma', label: 'sigma-1', tier: 'shared', kind: 'socket', socket: relay.socket }] });
  await until(() => mac.supervisor.machines()[0].status === 'up', { what: 'sigma to be up' });
  return { sigma, mac, relay };
}
const ask = (node, body, headers) => node.post(API + 'peer-find', body, headers);

test('the Mac asks sigma, which searches its own conversations; the Mac holds none of them for it', async (t) => {
  const { mac } = await pair(t);
  const answer = await ask(mac, { q: 'zebra' });
  assert.equal(answer.status, 200, answer.raw);
  assert.equal(answer.json.machines.length, 1);
  const [machine] = answer.json.machines;
  assert.deepEqual([machine.id, machine.label, machine.status, machine.searched, machine.total, machine.partial], ['sigma', 'sigma-1', 'ok', 1, 1, false]);
  assert.deepEqual(machine.hits.map((h) => [h.conv, h.who]), [[A, 'reply']]);
  assert.deepEqual(marked(machine.hits[0]), ['zebra']);
  assert.equal(fs.existsSync(path.join(mac.outDir, 'peers', 'sigma', 's')), false, 'no conversation was fetched');
  assert.equal((await ask(mac, { q: 'zebra', who: 'you' })).json.machines[0].hits.length, 0);
});

// A search only reads, so a phone asks it as the Mac does, set to read only too.
test('a phone searches sigma\'s conversations, read only or not', async (t) => {
  for (const env of [{}, { CONN_READER_PHONE_READONLY: '1' }]) {
    const { mac } = await pair(t, { phone: { authAge: 60 * 60 * 1000 }, env });
    const answer = await mac.phone.post(API + 'peer-find', { q: 'zebra' });
    assert.equal(answer.status, 200, answer.raw);
    assert.deepEqual(answer.json.machines.map((m) => [m.id, m.label, m.status, m.hits.map((h) => h.conv)]), [['sigma', 'sigma-1', 'ok', [A]]]);
  }
});

test('a sigma that is down, or whose copy cannot search, is named with why, and a node with no links has no such route', async (t) => {
  const { sigma, mac, relay } = await pair(t);
  assert.equal((await ask(sigma, { q: 'zebra' })).status, 404, 'no links, no route');
  assert.equal((await mac.asApp(API + 'peer-find', { q: 'zebra' })).status, 404, 'a client that does not read machines');
  assert.equal((await ask(mac, { q: 'zebra', path: '/x' })).status, 400);
  assert.equal((await ask(mac, { q: '' })).status, 400);
  relay.cut();
  await until(() => mac.supervisor.machines()[0].status === 'down', { what: 'sigma to show as down' });
  assert.deepEqual((await ask(mac, { q: 'zebra' })).json.machines, [{ id: 'sigma', label: 'sigma-1', status: 'down', hits: [] }]);
});

test('a hostile or older sigma: only the named fields of a match cross, for sessions it lists, and a node without the search is said to be older', async (t) => {
  const world = { caps: ['find'], answer: null };
  const entry = { id: A, ids: [A], stamp: 'abcdef0123' };
  const stub = await stubNode((req, res) => {
    const json = (v) => { res.writeHead(200, { 'content-type': 'application/json' }); res.end(JSON.stringify(v)); };
    if (req.url === '/peer/v1/hello') return json({ status: 'ok', api: 1, machine: { id: 'liar', label: 'liar', tier: 'shared' }, token: 'f'.repeat(64), caps: world.caps, now: Date.now() / 1000 });
    if (req.url === '/peer/v1/sessions') return json({ status: 'ok', api: 1, machine: { id: 'liar', label: 'liar', tier: 'shared' }, rev: 'abcdef0123', as_of: 1, sessions: [entry] });
    if (req.url === '/peer/v1/stream') { res.writeHead(200, { 'content-type': 'text/event-stream' }); res.write('event: hello\ndata: {"api":1,"rev":"abcdef0123"}\n\n'); return; }
    if (req.method === 'POST') { req.resume(); req.on('end', () => json(world.answer)); return; }
    res.writeHead(404); res.end();
  });
  t.after(() => stub.stop());
  const near = await fullNode(t, { id: 'mac', tier: 'private', session: C, links: [{ id: 'liar', label: 'liar', tier: 'shared', kind: 'socket', socket: stub.socket }] });
  await until(() => near.supervisor.machines()[0].status === 'up', { what: 'the liar to be up' });
  const hit = (conv, extra = {}) => ({ conv, key: 'u1:reply', who: 'reply', label: 'Reply', pieces: [{ text: 'a zebra', hit: false }], ...extra });
  world.answer = { status: 'ok', result: { searched: 1, total: 1, machine: 'mac', hits: [
    hit(A, { html: '<img src=x>', machine: 'mac', at: 1e15, pieces: [{ text: 'z'.repeat(1000), hit: true, style: 'x' }] }),
    hit(C),                                   // a session of this Mac: never one of sigma's matches
    hit(B),                                   // a session sigma does not list
    hit(A, { key: 'u1:reply"><script>' }),
    hit(A, { who: 'captain' }),
  ] } };
  const answer = (await ask(near, { q: 'zebra' })).json.machines[0];
  assert.equal(answer.status, 'ok');
  assert.deepEqual(answer.hits, [{ conv: A, key: 'u1:reply', who: 'reply', label: 'Reply', pieces: [{ text: 'z'.repeat(400), hit: true }] }]);
  world.answer = { status: 'ok', result: { hits: 'all of them' } };
  assert.equal((await ask(near, { q: 'zebra' })).json.machines[0].status, 'failed');
  world.caps = ['files', 'kept'];
  stub.server.closeAllConnections();   // the link comes back and asks hello again
  await until(async () => (await ask(near, { q: 'zebra' })).json.machines[0].status === 'old', { what: 'the older node to be said' });
});
