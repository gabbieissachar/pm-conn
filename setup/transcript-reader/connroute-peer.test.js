'use strict';

// node --test setup/transcript-reader/connroute-peer.test.js
// The route for Conn (connroute.js) and a far conversation (S1, README "One list"): the real api.js on a unix socket, a far node made of the real peer lane (peerkit.js) on another, the
// route's key made in memory. No TCP listener of any kind (the Host header names a port nothing listens on), no file shaped like a secret, everything under /tmp/<prefix>*.

const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('crypto');
const fs = require('fs');
const http = require('http');
const path = require('path');
const { create, TOKEN_HEADER } = require('./api');
const connroute = require('./connroute');
const peers = require('./peers');
const { A, B, C, tmp, turn, object, farNode, writeLive, until } = require('./peerkit');

const PORT = 18768;   // only the Host the route checks: nothing binds it
const ROUTE = '/api/transcript-reader/conn/';
const KEY = crypto.randomBytes(32);
const HEADER = { 'x-transcript-reader-conn': KEY.toString('hex') };

function ask(socket, target, headers = {}) {
  return new Promise((resolve, reject) => {
    const req = http.request({ socketPath: socket, path: target, method: 'GET', headers: { host: `localhost:${PORT}`, ...headers }, agent: false }, (res) => {
      const chunks = [];
      res.on('data', (c) => chunks.push(c));
      res.on('end', () => { const raw = Buffer.concat(chunks).toString('utf8'); let json = null; try { json = JSON.parse(raw); } catch { /* not json */ } resolve({ status: res.statusCode, headers: res.headers, raw, json }); });
    });
    req.on('error', reject);
    req.end();
  });
}

// A node of this machine ("mac", private) with the route for Conn on, over its own made-up lite page; `links` makes it list other machines.
async function node(t, { links = [] } = {}) {
  const base = tmp('cp-');
  const outDir = path.join(base, 'repo', 'setup', 'transcript-reader', 'out');
  const home = path.join(base, 'home');
  fs.mkdirSync(home, { recursive: true });
  writeLive(outDir, [{ id: C, object: object(C, [turn('mine', 'my reply')]), order: 1796637600 }], { asOf: 1796637700 });
  fs.writeFileSync(path.join(outDir, 'prototype.stamp'), '1796637700');
  fs.writeFileSync(path.join(outDir, 'sessions.txt'), C + '\n');
  const runner = async () => ({ code: 1, stdout: '', stderr: 'herdr is not running', timedOut: false, truncated: false });
  const supervisor = links.length ? peers.create({ machine: { id: 'mac', label: 'The Mac', tier: 'private' }, links, outDir, linkDir: tmp('lnk-'), backoff: () => 40, silenceMs: 20000 }) : null;
  const api = create({ root: path.join(base, 'repo'), outDir, port: PORT, runner, homeDir: home, tempRoots: [path.join(base, 'tmp')], claudeSessionsDir: path.join(base, 'sessions'), projectsDir: path.join(base, 'projects'), claudeHomes: [],
    codexSessionsDir: path.join(base, 'codex'), copilotHomeDir: path.join(base, 'copilot'), pinsFile: path.join(base, 'pins.json'), starsFile: path.join(base, 'stars.json'), sheetFlagsFile: path.join(base, 'flags.json'),
    hiddenFile: path.join(base, 'hidden.json'), replyQueueFile: path.join(base, 'queue.json'), folderPinsFile: path.join(base, 'folderpins.json'), env: {},
    connRoute: { file: '', random: () => KEY }, ...(supervisor ? { peers: supervisor } : {}) });
  const reader = path.join(base, 'reader.sock');
  const server = http.createServer((req, res) => { if (!api.handle(req, res, 'loopback')) { res.writeHead(404); res.end('not claimed'); } });
  await new Promise((resolve, reject) => { server.once('error', reject); server.listen(reader, resolve); });
  if (supervisor) supervisor.start();
  t.after(async () => { if (supervisor) supervisor.stop(); api.close(); server.closeAllConnections(); await new Promise((r) => server.close(r)); });
  const asConn = (name, extra = {}) => ask(reader, ROUTE + name, { ...HEADER, ...extra });
  return { api, supervisor, reader, asConn, base, outDir };
}
const link = (far, extra = {}) => ({ id: 'sigma', label: 'sigma-1', tier: 'shared', kind: 'socket', socket: far.socket, ...extra });
const sigmaUp = (n) => until(() => n.supervisor.machines()[0].status === 'up', { what: 'sigma to be up' });
const farGets = (far) => far.requests.filter((line) => line.includes('/sessions/')).length;

test('a far conversation is served to Conn by S1\'s own name, from the far node through the link, and the same bytes the page\'s route sends', async (t) => {
  const far = await farNode({ conversations: [{ id: A, object: object(A) }, { id: B, object: object(B) }] });
  t.after(() => far.stop());
  const n = await node(t, { links: [link(far)] });
  await sigmaUp(n);
  const got = await n.asConn(`live/m/sigma/s/${A}.json`);
  assert.equal(got.status, 200);
  assert.equal(got.headers['content-type'], 'application/json; charset=utf-8');
  assert.equal(got.headers['cache-control'], 'no-store');
  assert.equal(got.json.exchanges[0].input, 'hello');
  const viaPage = await ask(n.reader, `/setup/transcript-reader/out/live/m/sigma/s/${A}.json`, { 'sec-fetch-site': 'same-origin', 'sec-fetch-mode': 'cors', 'sec-fetch-dest': 'empty', 'x-transcript-reader-machines': '1', [TOKEN_HEADER]: n.api.guard.token });
  assert.equal(viaPage.status, 200);
  assert.equal(got.raw, viaPage.raw, 'the page and Conn read the same bytes');
  // this node's own conversation and index are as they were: the route's old names still work
  assert.equal((await n.asConn(`live/s/${C}.json`)).json.exchanges[0].input, 'mine');
  assert.equal((await n.asConn('live/index.json')).status, 200);
});

test('the route\'s index is the page\'s merged list with a link on: far sessions with their machine and object, and the machines block; with no links it is the build\'s own bytes', async (t) => {
  const far = await farNode({ conversations: [{ id: A, object: object(A) }, { id: B, object: object(B) }] });
  t.after(() => far.stop());
  const n = await node(t, { links: [link(far)] });
  await sigmaUp(n);
  const own = fs.readFileSync(path.join(n.outDir, 'live', 'index.json'), 'utf8');
  const index = await n.asConn('live/index.json');
  assert.equal(index.status, 200);
  assert.notEqual(index.raw, own, 'the merged list, not the build\'s own bytes');
  assert.deepEqual(index.json.conversations.map((c) => c.id).sort(), [A, B, C].sort());
  for (const id of [A, B]) {
    const entry = index.json.conversations.find((c) => c.id === id);
    assert.equal(entry.machine, 'sigma');
    assert.equal(entry.object, `m/sigma/s/${id}.json`);
    assert.equal((await n.asConn(`live/${entry.object}`)).status, 200, 'the object the entry names opens through the same route');
  }
  assert.equal(index.json.conversations.find((c) => c.id === C).machine, undefined, 'this machine\'s own session has no machine');
  assert.deepEqual(index.json.machines.map((m) => m.id), ['mac', 'sigma']);
  const viaPage = await ask(n.reader, '/setup/transcript-reader/out/live/index.json', { 'sec-fetch-site': 'same-origin', 'sec-fetch-mode': 'cors', 'sec-fetch-dest': 'empty', 'x-transcript-reader-machines': '1', [TOKEN_HEADER]: n.api.guard.token });
  assert.deepEqual(viaPage.json.conversations.map((c) => c.id), index.json.conversations.map((c) => c.id), 'the page\'s route lists the same sessions');
  const alone = await node(t);
  const bare = await alone.asConn('live/index.json');
  assert.equal(bare.raw, fs.readFileSync(path.join(alone.outDir, 'live', 'index.json'), 'utf8'), 'with no links: the build\'s own bytes');
  assert.equal(bare.json.machines, undefined);
});

// The native reader opens a listed file by its path on the machine it runs on and does not read the `machine` a far record carries, so this route names no far file at all.
test('a far conversation that names files reaches Conn without them, fresh or from the kept copy; the page\'s route keeps them, each bound to its machine', async (t) => {
  const doc = { id: '0123456789', name: 'notes.md', path: '/home/x/p/notes.md', dir: '/home/x/p', kind: 'md' };
  const named = object(A, [{ ...turn('hello', 'see notes.md'), documents: [doc.id], input_documents: [doc.id] }], { documents: { [doc.id]: doc } });
  const far = await farNode({ conversations: [{ id: A, object: named }] });
  t.after(() => far.stop());
  const n = await node(t, { links: [link(far)] });
  await sigmaUp(n);
  const viaPage = await ask(n.reader, `/setup/transcript-reader/out/live/m/sigma/s/${A}.json`, { 'sec-fetch-site': 'same-origin', 'sec-fetch-mode': 'cors', 'sec-fetch-dest': 'empty', 'x-transcript-reader-machines': '1', [TOKEN_HEADER]: n.api.guard.token });
  assert.equal(viaPage.json.documents[`sigma.${doc.id}`].machine, 'sigma');
  assert.deepEqual(viaPage.json.exchanges[0].documents, [`sigma.${doc.id}`]);
  const { documents, ...rest } = viaPage.json;
  const bare = { ...rest, exchanges: rest.exchanges.map(({ documents: _named, input_documents: _sent, ...kept }) => kept) };
  const fresh = await n.asConn(`live/m/sigma/s/${A}.json`);
  assert.equal(fresh.status, 200);
  assert.deepEqual(fresh.json, bare, 'the conversation as the page has it, less the files');
  assert.equal(fresh.raw.includes(doc.path), false, 'no path of the other machine\'s file');
  await far.stop();
  await until(() => n.supervisor.machines()[0].status === 'down', { what: 'sigma to be down' });
  const again = await n.asConn(`live/m/sigma/s/${A}.json`);
  assert.match(again.headers['x-peer-cached'], /^\d{9,11}$/, 'the copy kept from before');
  assert.deepEqual(again.json, bare);
});

test('no name outside S1\'s rule reaches the far node, and a machine this node has no link to is a 404', async (t) => {
  const far = await farNode({ conversations: [{ id: A, object: object(A) }] });
  t.after(() => far.stop());
  const n = await node(t, { links: [link(far)] });
  await sigmaUp(n);
  const before = farGets(far);
  const refused = [
    `live/m/SIGMA/s/${A}.json`, `live/m/1sigma/s/${A}.json`, `live/m/${'a'.repeat(17)}/s/${A}.json`, `live/m/sigma/n/${A}.json`, `live/m/sigma/a/${A}.json`, 'live/m/sigma/index.json',
    `live/m/sigma/x/s/${A}.json`, `live/m/sigma/s/${A}.json/x`, 'live/m/sigma/s/.json', `live/m/sigma/s/${'x'.repeat(65)}.json`, `live/m/sigma/s/${A}%2f..%2f.json`, `live/m/sigma/s/${A}.json.enc`,
    `live/m//s/${A}.json`, `live/m/sigma/s/${A}.html`, `live/m/sigma`, 'live/m/',
  ];
  for (const name of refused) assert.equal((await n.asConn(name)).status, 404, name);
  assert.equal(farGets(far), before, 'none of them asked the far node for anything');
  const unknown = await n.asConn(`live/m/nowhere/s/${A}.json`);
  assert.equal(unknown.status, 404, 'a machine this node has no link to');
  assert.equal(unknown.json.code, 'peer_unknown_machine');
  assert.equal(farGets(far), before);
  const gone = await n.asConn(`live/m/sigma/s/${C}.json`);   // a session the far node does not list
  assert.equal(gone.status, 404);
  assert.equal(gone.json.code, 'peer_gone');
  assert.equal(farGets(far), before, 'a session the far list does not name is refused before it is asked for');
  // the far name is the only way in: a far file name is never read from this machine's own folder
  fs.mkdirSync(path.join(n.outDir, 'live', 'm', 'sigma', 's'), { recursive: true });
  fs.writeFileSync(path.join(n.outDir, 'live', 'm', 'sigma', 's', `${B}.json`), JSON.stringify({ planted: true }));
  const planted = await n.asConn(`live/m/sigma/s/${B}.json`);
  assert.notEqual(planted.status, 200, 'a file planted under live/m/ is not served: a far name is answered by the link and nothing else');
  assert.equal(planted.raw.includes('planted'), false);
});

test('a node with no links answers a far name as not built, and opens no file for it', async (t) => {
  const n = await node(t);
  fs.mkdirSync(path.join(n.outDir, 'live', 'm', 'sigma', 's'), { recursive: true });
  fs.writeFileSync(path.join(n.outDir, 'live', 'm', 'sigma', 's', `${A}.json`), JSON.stringify({ planted: true }));
  const r = await n.asConn(`live/m/sigma/s/${A}.json`);
  assert.equal(r.status, 404);
  assert.equal(r.json.code, 'not_built');
  assert.equal(r.raw.includes('planted'), false);
});

test('a machine that stopped answering is read from the node\'s cache when the conversation was opened before, and is a 503 with its peer_ code when it was not', async (t) => {
  const far = await farNode({ conversations: [{ id: A, object: object(A) }, { id: B, object: object(B) }] });
  t.after(() => far.stop());
  const n = await node(t, { links: [link(far)] });
  await sigmaUp(n);
  const first = await n.asConn(`live/m/sigma/s/${A}.json`);
  assert.equal(first.status, 200);
  await far.stop();
  await until(() => n.supervisor.machines()[0].status === 'down', { what: 'sigma to be down' });
  const again = await n.asConn(`live/m/sigma/s/${A}.json`);
  assert.equal(again.status, 200, 'from the cache');
  assert.equal(again.raw, first.raw);
  assert.equal(first.headers['x-peer-cached'], undefined, 'a current copy says nothing');
  assert.match(again.headers['x-peer-cached'], /^\d{9,11}$/, 'a copy kept from before says when it was fetched, as the page\'s route does');
  const unopened = await n.asConn(`live/m/sigma/s/${B}.json`);
  assert.equal(unopened.status, 503);
  assert.equal(unopened.json.status, 'error');
  assert.match(unopened.json.code, /^peer_[a-z_]+$/);
  assert.match(unopened.json.message, /sigma-1/);
});

test('the key is still what opens it: no key, a wrong key, a page\'s token or a browser header is refused for a far name too', async (t) => {
  const far = await farNode({ conversations: [{ id: A, object: object(A) }] });
  t.after(() => far.stop());
  const n = await node(t, { links: [link(far)] });
  await sigmaUp(n);
  const target = ROUTE + `live/m/sigma/s/${A}.json`;
  const before = farGets(far);
  assert.equal((await ask(n.reader, target)).status, 403);
  assert.equal((await ask(n.reader, target, { 'x-transcript-reader-conn': KEY.toString('hex').replace(/.$/, (c) => (c === '0' ? '1' : '0')) })).status, 403);
  assert.equal((await ask(n.reader, target, { [TOKEN_HEADER]: n.api.guard.token })).status, 403);
  assert.equal((await ask(n.reader, target, { ...HEADER, origin: `http://localhost:${PORT}` })).status, 403);
  assert.equal((await ask(n.reader, target, { ...HEADER, 'sec-fetch-site': 'same-origin' })).status, 403);
  assert.equal((await ask(n.reader, target, { ...HEADER, host: 'evil.example' })).status, 403);
  assert.equal(farGets(far), before, 'nothing was fetched for any of them');
});

test('the page\'s route and Conn\'s route take the same far names and refuse the same ones: S1\'s rule from the README, as a table, through both real routes', async (t) => {
  const far = await farNode({ conversations: [{ id: A, object: object(A) }] });
  t.after(() => far.stop());
  const n = await node(t, { links: [link(far)] });
  await sigmaUp(n);
  // The rule (README "One list"): live/m/<machine>/s/<id>.json, a machine id of a lowercase letter then up to 15 lowercase letters, digits or hyphens, an id of 1 to 64 letters, digits, "_" or "-".
  // served: the name is taken and the far node gives it. named: the name is taken, and the link answers that it has no such machine or conversation (peer_unknown_machine, peer_gone, or peer_bad_id for an id the far lists never hold: the link takes a session id's shape only).
  // refused: the name is no far name at all (not_found), and nothing is asked of any link.
  const table = [
    [`m/sigma/s/${A}.json`, 'served'],
    [`m/sigma/s/${C}.json`, 'named', 'peer_gone'],
    ['m/sigma/s/ABC_def-9.json', 'named', 'peer_bad_id'],
    ['m/sigma/s/x.json', 'named', 'peer_bad_id'],
    [`m/sigma/s/${'x'.repeat(64)}.json`, 'named', 'peer_bad_id'],
    [`m/nowhere/s/${A}.json`, 'named', 'peer_unknown_machine'],
    [`m/a/s/${A}.json`, 'named', 'peer_unknown_machine'],
    [`m/s1-x/s/${A}.json`, 'named', 'peer_unknown_machine'],
    [`m/${'a'.repeat(16)}/s/${A}.json`, 'named', 'peer_unknown_machine'],
    [`m/${'a'.repeat(17)}/s/${A}.json`, 'refused'],
    [`m/Sigma/s/${A}.json`, 'refused'],
    [`m/sIgma/s/${A}.json`, 'refused'],
    [`m/1sigma/s/${A}.json`, 'refused'],
    [`m/-sigma/s/${A}.json`, 'refused'],
    [`m/sigma_1/s/${A}.json`, 'refused'],
    [`m/sigma.1/s/${A}.json`, 'refused'],
    [`m//s/${A}.json`, 'refused'],
    [`m/sigma/s/${'x'.repeat(65)}.json`, 'refused'],
    ['m/sigma/s/.json', 'refused'],
    ['m/sigma/s/a.b.json', 'refused'],
    [`m/sigma/s/${A}.json.enc`, 'refused'],
    [`m/sigma/s/${A}.html`, 'refused'],
    [`m/sigma/s/${A}.json%0A`, 'refused'],
    [`m/sigma/n/${A}.json`, 'refused'],
    [`m/sigma/x/s/${A}.json`, 'refused'],
    ['m/sigma/index.json', 'refused'],
    ['m/sigma', 'refused'],
    ['m/', 'refused'],
  ];
  const pageHeaders = { 'sec-fetch-site': 'same-origin', 'sec-fetch-mode': 'cors', 'sec-fetch-dest': 'empty', 'x-transcript-reader-machines': '1', [TOKEN_HEADER]: n.api.guard.token };
  const routes = {
    'the page\'s route': (name) => ask(n.reader, `/setup/transcript-reader/out/live/${name}`, pageHeaders),
    'Conn\'s route': (name) => n.asConn(`live/${name}`),
  };
  for (const [which, get] of Object.entries(routes)) {
    for (const [name, verdict, code] of table) {
      const before = farGets(far);
      const got = await get(name);
      const label = `${which}: ${name}`;
      if (verdict === 'served') { assert.equal(got.status, 200, label); assert.equal(got.json.exchanges[0].input, 'hello', label); continue; }
      assert.equal(got.status, 404, label);
      assert.equal(got.json && got.json.code, verdict === 'refused' ? 'not_found' : code, label);
      assert.equal(farGets(far), before, `${label}: nothing was asked of the far node`);
    }
  }
  // The answer sheet's name (m/<machine>/a/<id>.json) is the page's alone: a sheet's Send names a machine, which Conn's app does not.
  const sheet = `m/sigma/a/${A}.json`;
  const before = farGets(far);
  assert.equal((await routes['the page\'s route'](sheet)).json.code, 'peer_gone', 'the page\'s route takes the name; this far node offers no sheet');
  assert.equal((await routes['Conn\'s route'](sheet)).json.code, 'not_found');
  assert.equal(farGets(far), before, 'nothing was asked of the far node');
});
