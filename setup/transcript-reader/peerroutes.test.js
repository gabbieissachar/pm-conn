'use strict';

// node --test setup/transcript-reader/peerroutes.test.js
// The reader's routes for a node of several machines (api.js, README "One list"): the lite page's index with the other machines' sessions merged in, their conversations under live/m/<machine>/,
// the build stamp a page waits on, the peer lane on its own listener kind, and the script policy sent as a header. The server is the real api.js on unix sockets (no TCP listener, Herdr
// faked as not running), the far node is the real lane (peerkit.js). No secret-looking file.

const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('crypto');
const fs = require('fs');
const http = require('http');
const path = require('path');
const { create, TOKEN_HEADER, TOKEN_META } = require('./api');
const peers = require('./peers');
const { leavesFiles } = require('./server');
const { A, B, C, tmp, sha, turn, object, farNode, writeLive, until } = require('./peerkit');

const PORT = 18768;
const HOST = `localhost:${PORT}`;
const FETCH = { 'sec-fetch-site': 'same-origin', 'sec-fetch-mode': 'cors', 'sec-fetch-dest': 'empty' };
const MACHINES = { 'x-transcript-reader-machines': '1' };
const NAVIGATE = { 'sec-fetch-site': 'none', 'sec-fetch-mode': 'navigate', 'sec-fetch-dest': 'document' };
const LIVE = '/setup/transcript-reader/out/live/';
const SCRIPT = 'window.__page = 1;';
const HASH = 'sha256-' + crypto.createHash('sha256').update(SCRIPT).digest('base64');
const POLICY = `default-src 'none'; style-src 'unsafe-inline'; script-src '${HASH}'; connect-src 'self'; img-src 'self'; frame-src 'self'; base-uri 'none'; form-action 'none'`;
const PAGE = `<!doctype html><head><meta http-equiv="Content-Security-Policy" content="${POLICY}">${TOKEN_META}<title>lite</title></head><body><script>${SCRIPT}</script></body>`;

function listen(server, socket) { return new Promise((resolve, reject) => { server.once('error', reject); server.listen(socket, () => resolve()); }); }
function ask(socket, { method = 'GET', target, headers = {}, host = HOST }) {
  return new Promise((resolve, reject) => {
    const req = http.request({ socketPath: socket, path: target, method, headers: { host, ...headers }, agent: false }, (res) => {
      const chunks = [];
      res.on('data', (c) => chunks.push(c));
      res.on('end', () => { const raw = Buffer.concat(chunks).toString('utf8'); let json = null; try { json = JSON.parse(raw); } catch { /* not json */ } resolve({ status: res.statusCode, headers: res.headers, raw, json }); });
    });
    req.on('error', reject);
    req.end();
  });
}

// A node of this machine ("mac", private) over its own made-up lite page and objects; `links` makes it a node that lists other machines.
async function node(t, { links = [], withPeers = true, own = [{ id: C, object: object(C, [turn('mine', 'my reply')]), order: 1796637600 }], peerLane = null } = {}) {
  const base = tmp('rt-');
  const outDir = path.join(base, 'repo', 'setup', 'transcript-reader', 'out');
  const home = path.join(base, 'home');
  fs.mkdirSync(home, { recursive: true });
  writeLive(outDir, own, { asOf: 1796637700 });
  fs.writeFileSync(path.join(outDir, 'live', 'index.html'), PAGE);
  fs.writeFileSync(path.join(outDir, 'live', 'sheet.html'), PAGE.replace('lite', 'sheet'));
  fs.writeFileSync(path.join(outDir, 'prototype.stamp'), '1796637700');
  fs.writeFileSync(path.join(outDir, 'sessions.txt'), own.map((c) => c.id).join('\n') + '\n');
  const runner = async () => ({ code: 1, stdout: '', stderr: 'herdr is not running', timedOut: false, truncated: false });
  const supervisor = links.length ? peers.create({ machine: { id: 'mac', label: 'The Mac', tier: 'private' }, links, outDir, linkDir: tmp('lnk-'), backoff: () => 40, silenceMs: 20000 }) : null;
  const api = create({ root: path.join(base, 'repo'), outDir, port: PORT, runner, homeDir: home, tempRoots: [path.join(base, 'tmp')], claudeSessionsDir: path.join(base, 'sessions'), projectsDir: path.join(base, 'projects'), claudeHomes: [],
    codexSessionsDir: path.join(base, 'codex'), copilotHomeDir: path.join(base, 'copilot'), pinsFile: path.join(base, 'pins.json'), starsFile: path.join(base, 'stars.json'), sheetFlagsFile: path.join(base, 'flags.json'),
    hiddenFile: path.join(base, 'hidden.json'), replyQueueFile: path.join(base, 'queue.json'), folderPinsFile: path.join(base, 'folderpins.json'), env: {}, ...(withPeers && supervisor ? { peers: supervisor } : {}), ...(peerLane ? { peerLane } : {}) });
  const reader = path.join(base, 'reader.sock'), lane = path.join(base, 'peer.sock');
  const readerServer = http.createServer((req, res) => { if (!api.handle(req, res, 'loopback')) { res.writeHead(404); res.end('not claimed'); } });
  const laneServer = http.createServer((req, res) => { if (!api.handle(req, res, 'peer')) { res.writeHead(404); res.end('not claimed'); } });
  await listen(readerServer, reader);
  await listen(laneServer, lane);
  if (supervisor) supervisor.start();
  t.after(async () => { if (supervisor) supervisor.stop(); api.close(); readerServer.closeAllConnections(); laneServer.closeAllConnections(); await Promise.all([new Promise((r) => readerServer.close(r)), new Promise((r) => laneServer.close(r))]); });
  const token = api.guard.token;
  const asPage = (target, extra = {}) => ask(reader, { target, headers: { ...FETCH, ...MACHINES, [TOKEN_HEADER]: token, ...extra } });
  const open = (target) => ask(reader, { target, headers: NAVIGATE });
  return { api, supervisor, outDir, reader, lane, token, asPage, open, base };
}
const link = (far, extra = {}) => ({ id: 'sigma', label: 'sigma-1', tier: 'shared', kind: 'socket', socket: far.socket, ...extra });
const sigmaUp = (n) => until(() => n.supervisor.machines()[0].status === 'up', { what: 'sigma to be up' });

test('a node with no links serves the build\'s own index as it is, and holds no conversation of another machine', async (t) => {
  const n = await node(t);
  const index = await n.asPage(LIVE + 'index.json');
  assert.equal(index.status, 200);
  assert.equal(index.raw, fs.readFileSync(path.join(n.outDir, 'live', 'index.json'), 'utf8'), 'the same bytes');
  assert.equal(index.json.machines, undefined);
  assert.equal((await n.asPage(LIVE + `m/sigma/s/${A}.json`)).status, 404);
  const state = await n.asPage('/api/transcript-reader/state');
  assert.equal(state.json.stamps.reader, 1796637700);
});

test('the index lists the far machine\'s sessions beside the node\'s own, with the machines block, and the stamp the page waits on is the same number', async (t) => {
  const far = await farNode({ conversations: [{ id: A, object: object(A), order: 1796637900 }, { id: B, object: object(B), order: 1796637500 }] });
  t.after(() => far.stop());
  const n = await node(t, { links: [link(far)] });
  await sigmaUp(n);
  const index = await n.asPage(LIVE + 'index.json');
  assert.equal(index.status, 200);
  assert.deepEqual(index.json.conversations.map((c) => [c.id, c.machine || 'mac']), [[A, 'sigma'], [C, 'mac'], [B, 'sigma']]);
  assert.deepEqual(index.json.machines.map((m) => [m.id, m.status, Boolean(m.self)]), [['mac', 'up', true], ['sigma', 'up', false]]);
  const state = await n.asPage('/api/transcript-reader/state');
  assert.equal(state.json.stamps.reader, index.json.as_of, 'the page never asks again for what it has');
  assert.ok(index.json.as_of > 1796637700 - 1, 'at least the build\'s');
  assert.equal(index.json.conversations.find((c) => c.id === A).object, `m/sigma/s/${A}.json`);
  // a conversation of the far machine, served under live/m/<machine>/s/
  const object1 = await n.asPage(LIVE + `m/sigma/s/${A}.json`);
  assert.equal(object1.status, 200);
  assert.equal(object1.json.exchanges[0].input, 'hello');
  assert.equal(object1.headers['x-peer-cached'], undefined);
  assert.match(object1.headers['x-peer-stamp'], /^[0-9a-f]{16}$/);
  // the page's own guard holds for it: no token, no answer
  assert.equal((await ask(n.reader, { target: LIVE + `m/sigma/s/${A}.json`, headers: FETCH })).status, 403);
  assert.equal((await ask(n.reader, { target: LIVE + 'index.json', headers: FETCH })).status, 403);
  // names that are not a machine and a session id are not routes
  for (const target of [`m/SIGMA/s/${A}.json`, `m/sigma/s/${A}.json/../x`, `m/sigma/x/${A}.json`, `m/sigma/s/.json`, `m/../s/${A}.json`, `m/sigma/s/${A}%2f..%2f.json`]) {
    const answer = await n.asPage(LIVE + target);
    assert.ok([403, 404].includes(answer.status), `${target} -> ${answer.status}`);
  }
  assert.equal((await n.asPage(LIVE + `m/nowhere/s/${A}.json`)).status, 404, 'a machine this node has no link to');
});

test('a change on the far machine ends a page\'s wait for builds like a build does', async (t) => {
  const far = await farNode({ conversations: [{ id: A, object: object(A) }] });
  t.after(() => far.stop());
  const n = await node(t, { links: [link(far)] });
  await sigmaUp(n);
  const have = (await n.asPage('/api/transcript-reader/state')).json.stamps.reader;
  const waiting = n.asPage(`/api/transcript-reader/events?reader=${have}&wait=20000`);
  await new Promise((r) => setTimeout(r, 150));
  far.write([{ id: A, object: object(A, [turn('hello', 'hi there'), turn('later', 'a new reply')]) }]);
  const answer = await waiting;
  assert.equal(answer.status, 200);
  assert.ok(answer.json.stamps.reader > have, 'the stamp moved');
  const index = (await n.asPage(LIVE + 'index.json')).json;
  assert.equal(index.as_of >= answer.json.stamps.reader, true);
  assert.equal(index.conversations.find((c) => c.id === A).turns, 2);
});

test('a far machine that is not reachable is listed greyed, its opened conversations read from the node\'s cache with the time said, and an unopened one says where it lives', async (t) => {
  const far = await farNode({ conversations: [{ id: A, object: object(A) }, { id: B, object: object(B) }] });
  t.after(() => far.stop());
  const n = await node(t, { links: [link(far)] });
  await sigmaUp(n);
  assert.equal((await n.asPage(LIVE + `m/sigma/s/${A}.json`)).status, 200);        // opened once: kept
  await far.stop();
  await until(() => n.supervisor.machines()[0].status === 'down');
  const index = (await n.asPage(LIVE + 'index.json')).json;
  const sigma = index.machines.find((m) => m.id === 'sigma');
  assert.equal(sigma.status, 'down');
  assert.ok(sigma.since > 0);
  assert.equal(index.conversations.filter((c) => c.machine === 'sigma').length, 2, 'its last list stays');
  assert.equal(index.conversations.find((c) => c.id === C).machine, undefined, 'this machine\'s own session is untouched');
  assert.equal((await n.asPage('/api/transcript-reader/state')).status, 200, 'this node\'s own state still answers');
  const kept = await n.asPage(LIVE + `m/sigma/s/${A}.json`);
  assert.equal(kept.status, 200);
  assert.match(kept.headers['x-peer-cached'], /^\d+$/);
  const lost = await n.asPage(LIVE + `m/sigma/s/${B}.json`);
  assert.equal(lost.status, 503);
  assert.equal(decodeURIComponent(lost.headers['x-peer-down']), 'This conversation lives on sigma-1, which is not reachable.');
  assert.equal(lost.json.code, 'peer_down');
  assert.equal(lost.headers['access-control-allow-origin'], undefined);
  // this node's own conversation is served as ever
  assert.equal((await n.asPage(LIVE + `s/${C}.json`)).status, 200);
});

test('the peer lane answers on its own listener kind and nothing else does: the page\'s routes are not on it, and its routes are not on the page\'s listener', async (t) => {
  const n = await node(t, { peerLane: { machine: { id: 'mac', label: 'The Mac', tier: 'private' }, commit: 'a'.repeat(40) }, own: [{ id: C, object: object(C), order: 1796637600 }] });
  const hello = await ask(n.lane, { target: '/peer/v1/hello', host: 'peer' });
  assert.equal(hello.status, 200);
  assert.deepEqual(hello.json.machine, { id: 'mac', label: 'The Mac', tier: 'private' });
  const list = await ask(n.lane, { target: '/peer/v1/sessions', host: 'peer', headers: { 'x-peer-token': hello.json.token } });
  assert.equal(list.status, 200);
  assert.deepEqual(list.json.sessions.map((s) => s.id), [C]);
  const turns = await ask(n.lane, { target: `/peer/v1/sessions/${C}/turns`, host: 'peer', headers: { 'x-peer-token': hello.json.token } });
  assert.equal(turns.json.exchanges[0].input, 'hello');
  // the page's routes and pages are not reachable from the peer lane, with the page's own token or without it
  for (const target of ['/api/transcript-reader/state', LIVE + 'index.json', LIVE + 'index.html', '/api/transcript-reader/send', '/']) {
    for (const headers of [{}, { ...FETCH, [TOKEN_HEADER]: n.token }, { 'x-peer-token': hello.json.token }]) {
      const answer = await ask(n.lane, { target, host: 'peer', headers });
      assert.ok([403, 404].includes(answer.status), `${target} on the peer lane -> ${answer.status}`);
      assert.equal(/"exchanges"|"conversations"|reader-token/.test(answer.raw), false, target);
    }
  }
  // the peer lane's routes are not on the page's listener
  assert.equal((await ask(n.reader, { target: '/peer/v1/hello' })).status, 404);
  assert.equal((await ask(n.reader, { target: '/peer/v1/sessions', headers: { 'x-peer-token': hello.json.token } })).status, 404);
});

test('a token header with characters above 0x7f, of the right length in characters and the wrong one in bytes, is refused and the lane stays up', async (t) => {
  const n = await node(t, { peerLane: { machine: { id: 'mac', label: 'The Mac', tier: 'private' }, commit: 'a'.repeat(40) }, own: [{ id: C, object: object(C), order: 1796637600 }] });
  const hello = await ask(n.lane, { target: '/peer/v1/hello', host: 'peer' });
  for (const given of ['\u00e9'.repeat(64), '\u00e9'.repeat(32), '', 'x'.repeat(63), 'x'.repeat(65)]) {
    const answer = await ask(n.lane, { target: '/peer/v1/sessions', host: 'peer', headers: { 'x-peer-token': given } });
    assert.equal(answer.status, 403, JSON.stringify(given.slice(0, 4)) + ' x ' + given.length);
  }
  const list = await ask(n.lane, { target: '/peer/v1/sessions', host: 'peer', headers: { 'x-peer-token': hello.json.token } });
  assert.equal(list.status, 200, 'the right token still opens it, and the node is still answering');
});

test('a stop cleans up after a node that has a peer lane even when it has no links and no socket for its page', () => {
  assert.equal(leavesFiles({ socket: '/tmp/a.sock' }, null), true);
  assert.equal(leavesFiles({ socket: null, peerSocket: '/tmp/p.sock' }, null), true, 'a private machine with the lane on and no links');
  assert.equal(leavesFiles({ socket: null, peerSocket: null }, { enabled: true }), true, 'a link\'s ssh');
  assert.equal(leavesFiles({ socket: null, peerSocket: null }, null), false, 'a plain TCP server leaves nothing');
});

test('a node with no peer lane answers 404 on its peer listener', async (t) => {
  const n = await node(t);
  assert.equal((await ask(n.lane, { target: '/peer/v1/hello', host: 'peer' })).status, 404);
});

test('the page is sent under the policy its own meta tag carries, as a header too, with frame-ancestors; a page with no policy gets frame-ancestors alone', async (t) => {
  const n = await node(t);
  for (const name of ['index.html', 'sheet.html']) {
    const page = await n.open(LIVE + name);
    assert.equal(page.status, 200);
    assert.equal(page.headers['content-security-policy'], `${POLICY}; frame-ancestors 'none'`);
    const script = /<script>([^<]*)<\/script>/.exec(page.raw)[1];
    assert.equal('sha256-' + crypto.createHash('sha256').update(script).digest('base64'), /script-src '(sha256-[^']+)'/.exec(page.headers['content-security-policy'])[1], 'the policy admits the page\'s one script and nothing else');
    assert.equal(/unsafe-eval|unsafe-inline'[^;]*script|script-src[^;]*unsafe-inline/.test(page.headers['content-security-policy']), false, 'no inline script, no eval');
  }
  // a page with no policy of its own
  fs.writeFileSync(path.join(n.outDir, 'live', 'sheet.html'), '<!doctype html><head><title>plain</title></head><body>no policy here</body>');
  assert.equal((await n.open(LIVE + 'sheet.html')).headers['content-security-policy'], "frame-ancestors 'none'");
  // a policy that is not plain text is not copied
  fs.writeFileSync(path.join(n.outDir, 'live', 'index.html'), PAGE.replace(POLICY, "default-src 'none'; script-src 'unsafe-inline' <b>"));
  assert.equal((await n.open(LIVE + 'index.html')).headers['content-security-policy'], "frame-ancestors 'none'");
});
