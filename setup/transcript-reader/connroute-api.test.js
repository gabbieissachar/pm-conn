'use strict';

// The route for Conn as api.js wires it (connroute.js has its own cases). Run: node --test setup/transcript-reader/connroute-api.test.js
// An api.create() over a scratch copy of the out/ folder, called through its own handle() by an in-process server on a port the system picks. It never calls publishConn(),
// so no key file is written, and it asks only for names whose readers touch the scratch folder (not `state` or `open-asks`, which read Herdr).

const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('crypto');
const fs = require('fs');
const http = require('http');
const net = require('net');
const os = require('os');
const path = require('path');
const { create, TOKEN_HEADER } = require('./api');

const freePort = () => new Promise((resolve) => { const s = net.createServer().listen(0, '127.0.0.1', () => { const { port } = s.address(); s.close(() => resolve(port)); }); });

async function world(t, options = {}) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'reader-connroute-'));
  const out = path.join(root, 'setup', 'transcript-reader', 'out');
  fs.mkdirSync(path.join(out, 'live', 's'), { recursive: true });
  fs.mkdirSync(path.join(out, 'steps'), { recursive: true });
  fs.writeFileSync(path.join(out, 'live', 'index.json'), JSON.stringify({ conversations: [] }));
  fs.writeFileSync(path.join(out, 'live', 's', 'abc-1.json'), JSON.stringify({ id: 'abc-1' }));
  fs.writeFileSync(path.join(out, 'steps', 'abc-1.json'), JSON.stringify({ outputs: { 'u1:1': 'kept output' } }));
  const port = await freePort();
  // Every store the reads touch lives in the scratch folder, so the machine's own pins, stars and hidden turns are never read.
  const stores = Object.fromEntries(['pinsFile', 'starsFile', 'sheetFlagsFile', 'hiddenFile'].map((name) => [name, path.join(root, `${name}.json`)]));
  const api = create({ root, port, worker: false, watch: false, env: { PATH: process.env.PATH }, ...stores, ...options });
  const server = http.createServer((req, res) => {
    const listener = req.headers['x-test-listener'] || 'loopback';
    if (!api.handle(req, res, listener)) { res.writeHead(404); res.end('Not found'); }
  });
  await new Promise((resolve) => server.listen(port, '127.0.0.1', resolve));
  t.after(() => { api.close(); return new Promise((resolve) => server.close(resolve)); });
  const get = (urlPath, headers = {}) => new Promise((resolve, reject) => {
    http.get({ host: '127.0.0.1', port, path: urlPath, headers: { Host: 'localhost:' + port, ...headers } }, (res) => {
      let raw = '';
      res.on('data', (c) => { raw += c; });
      res.on('end', () => { let body = null; try { body = JSON.parse(raw); } catch { /* not JSON */ } resolve({ status: res.statusCode, headers: res.headers, raw, body }); });
    }).on('error', reject);
  });
  return { api, port, get, root };
}

test('the route is off unless it is asked for: a server made with no option answers the path as any unknown route (the page guard refuses it)', async (t) => {
  const w = await world(t);
  assert.equal(w.api.publishConn(), false, 'nothing to publish');
  const r = await w.get('/api/transcript-reader/conn/ping', { 'x-transcript-reader-conn': 'x'.repeat(64) });
  assert.equal(r.status, 403);
  assert.equal(r.body.code, 'refused');
});

test('on, it answers the lite objects, the steps and the stores to the key, and publishes the record through the writer it was given', async (t) => {
  const key = crypto.randomBytes(32);
  const written = [];
  const w = await world(t, { connRoute: { file: '/scratch/c.json', random: () => key, publishFile: (file, text, mode) => written.push({ file, text, mode }) } });
  const header = { 'x-transcript-reader-conn': key.toString('hex') };
  assert.equal(w.api.publishConn(), true);
  assert.equal(written.length, 1);
  assert.equal(written[0].mode, 0o600);
  assert.deepEqual(JSON.parse(written[0].text), { version: 1, port: w.port, key: key.toString('hex'), pid: process.pid, started: JSON.parse(written[0].text).started });
  assert.deepEqual((await w.get('/api/transcript-reader/conn/live/index.json', header)).body, { conversations: [] });
  assert.deepEqual((await w.get('/api/transcript-reader/conn/live/s/abc-1.json', header)).body, { id: 'abc-1' });
  assert.equal((await w.get('/api/transcript-reader/conn/live/s/missing.json', header)).status, 404);
  assert.deepEqual((await w.get('/api/transcript-reader/conn/steps?conv=abc-1', header)).body, { status: 'ok', outputs: { 'u1:1': 'kept output' } });
  assert.deepEqual((await w.get('/api/transcript-reader/conn/ping', header)).body, { status: 'ok', route: 'conn', version: 1 });
  for (const name of ['pins', 'stars', 'hidden', 'reply-queue']) {
    const r = await w.get(`/api/transcript-reader/conn/${name}`, header);
    assert.equal(r.body.status, 'ok', name);
    assert.equal(typeof r.body.rev, 'number', name);
  }
  assert.equal((await w.get('/api/transcript-reader/conn/permissions', header)).status, 404);
  assert.equal((await w.get('/api/transcript-reader/conn/ping', { ...header, Origin: `http://localhost:${w.port}` })).status, 403);
});

test('close takes the record back through the blanker, for this reader\'s key', async (t) => {
  const key = crypto.randomBytes(32);
  const blanked = [];
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'reader-connroute-'));
  const api = create({ root, port: await freePort(), worker: false, watch: false, env: { PATH: process.env.PATH }, connRoute: { file: '/scratch/c.json', random: () => key, publishFile: () => {}, unpublishFile: (file, k) => blanked.push({ file, k }) } });
  api.publishConn();
  api.close();
  assert.deepEqual(blanked, [{ file: '/scratch/c.json', k: key.toString('hex') }]);
});

test('the page route for the same objects still needs the page token (the route for Conn did not open it)', async (t) => {
  const w = await world(t, { connRoute: { file: '' } });
  const anon = await w.get('/setup/transcript-reader/out/live/index.json');
  assert.equal(anon.status, 403);
  const token = w.api.guard.token;
  const page = await w.get('/setup/transcript-reader/out/live/index.json', { [TOKEN_HEADER]: token });
  assert.equal(page.status, 200);
  assert.deepEqual(page.body, { conversations: [] });
  const steps = await w.get('/api/transcript-reader/steps?conv=abc-1', { [TOKEN_HEADER]: token });
  assert.deepEqual(steps.body, { status: 'ok', outputs: { 'u1:1': 'kept output' } });
  const none = await w.get('/api/transcript-reader/steps?conv=nothing-here', { [TOKEN_HEADER]: token });
  assert.deepEqual(none.body, { status: 'ok', outputs: {} });
  const pins = await w.get('/api/transcript-reader/pins', { [TOKEN_HEADER]: token });
  assert.equal(pins.body.status, 'ok');
});

test('the page token does not open the route for Conn, and the route does not open the page', async (t) => {
  const w = await world(t, { connRoute: { file: '' } });
  const token = w.api.guard.token;
  const r = await w.get('/api/transcript-reader/conn/pins', { [TOKEN_HEADER]: token });
  assert.equal(r.status, 403);
  assert.equal(r.body.message, 'Missing or invalid key.');
  assert.ok(!r.raw.includes(token));
});

test('the tailnet listeners do not serve the route, whatever it carries', async (t) => {
  const w = await world(t, { connRoute: { file: '' } });
  for (const listener of ['tailnet', 'tailnet-https']) {
    const r = await w.get('/api/transcript-reader/conn/ping', { 'x-test-listener': listener });
    assert.equal(r.status, 403, listener);
    assert.equal(r.raw.includes('Not served'), true);
  }
});
