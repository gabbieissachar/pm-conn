'use strict';

// The route for Conn (connroute.js). Run: node --test setup/transcript-reader/connroute.test.js
// An in-process server on a port the system picks, on 127.0.0.1. The key is made when the test runs and kept in memory; the record is written through a recorder, so no file
// of any kind is written, and the wrong key is the right one with its last character changed.

const test = require('node:test');
const assert = require('node:assert/strict');
const http = require('http');
const net = require('net');
const { makeConnRoute, makeFileWriters, parseName, defaultFile } = require('./connroute');

const readers = () => ({
  calls: [],
  object(name) { this.calls.push(['object', name]); return Promise.resolve(name === 'index.json' || name.startsWith('s/') || name.startsWith('m/sigma/s/') ? Buffer.from(JSON.stringify({ object: name })) : null); },
  steps(conv) { this.calls.push(['steps', conv]); return { 'u1:1': `output of ${conv}` }; },
  openAsks() { this.calls.push(['openAsks']); return { asks: [] }; },
  registeredSessions() { this.calls.push(['registeredSessions']); return { available: true, sessions: [] }; },
  pins() { this.calls.push(['pins']); return { rev: 1, pins: [] }; },
  stars() { this.calls.push(['stars']); return { rev: 2, order: [] }; },
  hidden() { this.calls.push(['hidden']); return { rev: 3, hidden: [] }; },
  replyQueue() { this.calls.push(['replyQueue']); return { rev: 4, queue: [] }; },
  state() { this.calls.push(['state']); return { stamps: {}, panes: {} }; },
});

// The route behind a real HTTP server on a free loopback port. `listener` is what the reader's server would call this listener.
async function world(t, { listener = 'loopback', file = '/not/written/conn-route.json', rec } = {}) {
  const reads = readers();
  const written = [];
  const blanked = [];
  const holder = {};
  const server = http.createServer((req, res) => {
    const url = new URL(req.url, 'http://localhost');
    if (holder.route.match(url.pathname)) holder.route.handle(req, res, listener, url);
    else { res.writeHead(404); res.end('other'); }
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const port = server.address().port;
  holder.route = makeConnRoute({
    port, file, readers: reads,
    publishFile: (path, text, mode) => written.push({ path, text, mode }),
    unpublishFile: (path, key) => blanked.push({ path, key }),
    now: () => 1_700_000_000_000, pid: 4242, ...(rec || {}),
  });
  t.after(() => new Promise((resolve) => server.close(resolve)));
  const route = holder.route;
  const get = (path, headers = {}, method = 'GET') => new Promise((resolve, reject) => {
    const req = http.request({ host: '127.0.0.1', port, path, method, headers: { Host: `localhost:${port}`, ...headers } }, (res) => {
      const chunks = [];
      res.on('data', (c) => chunks.push(c));
      res.on('end', () => {
        const raw = Buffer.concat(chunks).toString();
        let body = null;
        try { body = JSON.parse(raw); } catch { /* not JSON */ }
        resolve({ status: res.statusCode, headers: res.headers, raw, body });
      });
    });
    req.on('error', reject);
    req.end();
  });
  const ok = (path, extra = {}) => get('/api/transcript-reader/conn/' + path, { 'x-transcript-reader-conn': route.key, ...extra });
  return { route, reads, written, blanked, port, get, ok };
}

const NAMES_WITH_READERS = [
  ['open-asks', 'openAsks'], ['registered-sessions', 'registeredSessions'], ['pins', 'pins'], ['stars', 'stars'], ['hidden', 'hidden'], ['reply-queue', 'replyQueue'], ['state', 'state'],
];

test('every listed route answers its reader to a request with the key, and says ok', async (t) => {
  const w = await world(t);
  for (const [name, reader] of NAMES_WITH_READERS) {
    const r = await w.ok(name);
    assert.equal(r.status, 200, name);
    assert.equal(r.body.status, 'ok', name);
    assert.deepEqual(w.reads.calls.at(-1), [reader], name);
    assert.equal(r.headers['cache-control'], 'no-store');
    assert.equal(r.headers['access-control-allow-origin'], undefined, 'no CORS header');
  }
  const steps = await w.ok('steps?conv=abc_1-2');
  assert.deepEqual(steps.body, { status: 'ok', outputs: { 'u1:1': 'output of abc_1-2' } });
  const ping = await w.ok('ping');
  assert.deepEqual(ping.body, { status: 'ok', route: 'conn', version: 1 });
});

test('the lite page objects are served as the bytes the reader holds, and one that is not built is a 404', async (t) => {
  const w = await world(t);
  const index = await w.ok('live/index.json');
  assert.deepEqual(index.body, { object: 'index.json' });
  assert.equal(index.headers['content-type'], 'application/json; charset=utf-8');
  assert.deepEqual((await w.ok('live/s/abc-1.json')).body, { object: 's/abc-1.json' });
  assert.equal((await w.ok('live/n/abc-1.json')).status, 404, 'the stand-in has no n/ object');
  assert.equal((await w.ok('live/a/abc-1.json')).status, 404);
  assert.deepEqual(w.reads.calls.map((c) => c[1]), ['index.json', 's/abc-1.json', 'n/abc-1.json', 'a/abc-1.json']);
});

test('a request without the key, with a wrong key or with a key of the wrong length is refused before any reader runs', async (t) => {
  const w = await world(t);
  const wrong = w.route.key.slice(0, -1) + (w.route.key.endsWith('0') ? '1' : '0');
  for (const headers of [{}, { 'x-transcript-reader-conn': wrong }, { 'x-transcript-reader-conn': w.route.key.slice(1) }, { 'x-transcript-reader-conn': '' }, { 'x-transcript-reader-conn': w.route.key + '0' }]) {
    const r = await w.get('/api/transcript-reader/conn/pins', headers);
    assert.equal(r.status, 403);
    assert.equal(r.body.code, 'refused');
    assert.ok(!r.raw.includes(w.route.key), 'the key is never echoed');
  }
  assert.deepEqual(w.reads.calls, []);
});

test('a request a browser could have made is refused even with the key: an Origin, or any Sec-Fetch header', async (t) => {
  const w = await world(t);
  for (const extra of [{ Origin: `http://localhost:${w.port}` }, { Origin: 'null' }, { 'Sec-Fetch-Site': 'same-origin' }, { 'Sec-Fetch-Mode': 'cors' }, { 'Sec-Fetch-Dest': 'empty' }]) {
    const r = await w.ok('pins', extra);
    assert.equal(r.status, 403, JSON.stringify(extra));
    assert.equal(r.body.message, 'Not for a page.');
  }
  assert.deepEqual(w.reads.calls, []);
});

test('the Host must be loopback on the served port', async (t) => {
  const w = await world(t);
  for (const host of [`localhost:${w.port + 1}`, `example.com:${w.port}`, 'localhost', `evil.localhost:${w.port}`, `127.0.0.2:${w.port}`]) {
    const r = await w.ok('pins', { Host: host });
    assert.equal(r.status, 403, `Host "${host}"`);
  }
  for (const host of [`localhost:${w.port}`, `127.0.0.1:${w.port}`, `[::1]:${w.port}`, `LOCALHOST:${w.port}`]) assert.equal((await w.ok('pins', { Host: host })).status, 200, `Host "${host}"`);
});

test('only GET: POST, PUT, DELETE and HEAD are refused', async (t) => {
  const w = await world(t);
  for (const method of ['POST', 'PUT', 'DELETE', 'PATCH']) {
    const r = await w.get('/api/transcript-reader/conn/pins', { 'x-transcript-reader-conn': w.route.key }, method);
    assert.equal(r.status, 405, method);
  }
  const head = await w.get('/api/transcript-reader/conn/pins', { 'x-transcript-reader-conn': w.route.key }, 'HEAD');
  assert.equal(head.status, 405);
  assert.deepEqual(w.reads.calls, []);
});

// A path with dot segments (`conn/../pins`, `%2e%2e/pins`) is made into another path by the HTTP client before it is sent, and so never reaches this route as a name; in the reader the
// page guard answers it (connroute-api.test.js). What this route sees is only what the list matches.
test('a name outside the list is a 404, and so is an id that is not a plain id', async (t) => {
  const w = await world(t);
  const names = [
    '', 'unknown', 'pins/extra', 'permissions', 'board-sessions', 'events', 'sheet-flags', 'page', 'delta', 'send', 'upload', 'board-mark', 'rerender',
    'live/index.html', 'live/sheet.html', 'live/s/a/b.json', 'live/x/abc.json', 'live/s/.json', 'live/s/' + 'a'.repeat(65) + '.json', 'live/s/a%20b.json', 'live/s/a%2fb.json',
    'live/s/..%2f..%2fx.json', 'live//s/abc.json', 'hosted/index.json', 'live/s/abc.json.enc', 'live/index.json/', 'pins/', 'Pins',
  ];
  for (const name of names) {
    const r = await w.ok(name);
    assert.equal(r.status, 404, `"${name}"`);
  }
  assert.deepEqual(w.reads.calls, []);
});

test('steps needs a plain conversation id', async (t) => {
  const w = await world(t);
  for (const q of ['steps', 'steps?conv=', 'steps?conv=a/b', 'steps?conv=a%2fb', 'steps?conv=' + 'a'.repeat(65), 'steps?conv=a.b']) assert.equal((await w.ok(q)).status, 400, q);
  assert.equal((await w.ok('steps?conv=' + 'a'.repeat(64))).status, 200);
});

test('the tailnet and TLS listeners never serve it, key or no key', async (t) => {
  for (const listener of ['tailnet', 'tailnet-https', 'something-else']) {
    const w = await world(t, { listener });
    for (const headers of [{}, null]) {
      const r = headers ? await w.get('/api/transcript-reader/conn/pins', headers) : await w.ok('pins');
      assert.equal(r.status, 403, listener);
      assert.equal(r.body.message, 'Not served here.');
    }
    assert.deepEqual(w.reads.calls, []);
  }
});

test('a reader that fails answers 500 and says nothing of the failure or the key', async (t) => {
  const w = await world(t, { rec: { readers: { ...readers(), pins() { throw new Error('boom with details'); } } } });
  const r = await w.ok('pins');
  assert.equal(r.status, 500);
  assert.ok(!r.raw.includes('boom'));
  assert.ok(!r.raw.includes(w.route.key));
});

test('a key header with bytes above 0x7f (right length in characters, wrong in bytes) is refused, and the reader stays up', async (t) => {
  const w = await world(t);
  const raw = (headerBytes) => new Promise((resolve, reject) => {
    const socket = net.connect(w.port, '127.0.0.1');
    const chunks = [];
    socket.on('data', (c) => chunks.push(c));
    socket.on('error', reject);
    socket.on('close', () => resolve(Buffer.concat(chunks).toString('latin1')));
    socket.write(Buffer.concat([Buffer.from(`GET /api/transcript-reader/conn/pins HTTP/1.1\r\nHost: localhost:${w.port}\r\nConnection: close\r\nx-transcript-reader-conn: `), headerBytes, Buffer.from('\r\n\r\n')]));
  });
  const answer = await raw(Buffer.alloc(64, 0xe9));
  assert.match(answer, /^HTTP\/1\.1 403 /);
  assert.deepEqual(w.reads.calls, []);
  assert.equal((await w.ok('ping')).status, 200, 'the server is still answering');
});

test('a reader\'s own refusal (a status and a code) is passed on; any other failure is a plain 500', async (t) => {
  const refusal = Object.assign(new Error('Not built yet.'), { status: 404, code: 'not_built' });
  const w = await world(t, { rec: { readers: { ...readers(), openAsks() { throw refusal; }, pins() { throw Object.assign(new Error('odd'), { status: 500, code: 'x' }); } } } });
  const own = await w.ok('open-asks');
  assert.equal(own.status, 404);
  assert.deepEqual(own.body, { status: 'error', code: 'not_built', message: 'Not built yet.' });
  assert.equal((await w.ok('pins')).status, 500, 'a 5xx is not passed on');
});

test('the key is 64 hex characters, made from the injected random source, and differs between two routes', () => {
  const made = [];
  const a = makeConnRoute({ port: 1234, readers: readers(), random: (n) => { made.push(n); return Buffer.alloc(n, 10); } });
  assert.equal(a.key, '0a'.repeat(32));
  assert.deepEqual(made, [32]);
  const b = makeConnRoute({ port: 1234, readers: readers() });
  const c = makeConnRoute({ port: 1234, readers: readers() });
  assert.match(b.key, /^[0-9a-f]{64}$/);
  assert.notEqual(b.key, c.key);
});

test('a route needs the served port', () => {
  for (const port of [undefined, 0, -1, 70000, 1.5, '8768']) assert.throws(() => makeConnRoute({ port, readers: readers() }), /served port/);
});

test('publish hands the writer the record Conn reads, at mode 0600, and unpublish asks for the blanking of its own key', async (t) => {
  const w = await world(t, { file: '/scratch/conn-route.json' });
  assert.equal(w.route.publish(), true);
  assert.equal(w.written.length, 1);
  const [{ path, text, mode }] = w.written;
  assert.equal(path, '/scratch/conn-route.json');
  assert.equal(mode, 0o600);
  assert.deepEqual(JSON.parse(text), { version: 1, port: w.port, key: w.route.key, pid: 4242, started: 1_700_000_000 });
  w.route.unpublish();
  assert.deepEqual(w.blanked, [{ path: '/scratch/conn-route.json', key: w.route.key }]);
});

test('a file that cannot be written leaves the reader running: publish says false and nothing throws', async (t) => {
  const w = await world(t, { rec: { publishFile: () => { throw new Error('read-only folder'); }, unpublishFile: () => { throw new Error('gone'); } } });
  assert.equal(w.route.publish(), false);
  assert.doesNotThrow(() => w.route.unpublish());
});

test('with no file named, nothing is published', async (t) => {
  const w = await world(t, { file: '' });
  assert.equal(w.route.publish(), false);
  assert.deepEqual(w.written, []);
});

test('the real writers, on a recording fs: the folder at 0700, a temp file at 0600 renamed over the record; blanking only a record that holds this key', () => {
  const log = [];
  const files = new Map();
  const fs = {
    mkdirSync: (p, o) => log.push(['mkdir', p, o.mode, o.recursive]),
    writeFileSync: (p, text, o) => { log.push(['write', p, o.mode]); files.set(p, text); },
    renameSync: (a, b) => { log.push(['rename', a, b]); files.set(b, files.get(a)); files.delete(a); },
    readFileSync: (p) => { if (!files.has(p)) throw new Error('ENOENT'); return files.get(p); },
  };
  const { writeOwnerOnly, blankIfKey } = makeFileWriters(fs, require('path').posix);
  writeOwnerOnly('/conf/dir/conn-route.json', '{"key":"k1"}', 0o600);
  assert.deepEqual(log[0], ['mkdir', '/conf/dir', 0o700, true]);
  assert.equal(log[1][0], 'write');
  assert.equal(log[1][2], 0o600);
  assert.ok(log[1][1].startsWith('/conf/dir/conn-route.json.') && log[1][1].endsWith('.tmp'));
  assert.deepEqual(log[2], ['rename', log[1][1], '/conf/dir/conn-route.json']);
  blankIfKey('/conf/dir/conn-route.json', 'k2');
  assert.equal(files.get('/conf/dir/conn-route.json'), '{"key":"k1"}', 'another reader\'s record is left alone');
  blankIfKey('/conf/dir/conn-route.json', 'k1');
  assert.deepEqual(JSON.parse(files.get('/conf/dir/conn-route.json')), { version: 1, port: 0, key: '', pid: 0, started: 0 });
  assert.throws(() => blankIfKey('/conf/dir/missing.json', 'k1'), 'a missing record throws, and the route swallows it');
});

test('the file path: the environment names it, else the owner\'s config folder', () => {
  assert.equal(defaultFile({ CONN_READER_CONN_FILE: '/elsewhere/c.json' }, '/home/x'), '/elsewhere/c.json');
  assert.equal(defaultFile({}, '/home/x'), '/home/x/.config/conn-transcript-reader/conn-route.json');
});

test('parseName reads only the names in the list', () => {
  assert.deepEqual(parseName('live/s/abc.json'), { kind: 'object', name: 's/abc.json' });
  assert.deepEqual(parseName('pins'), { kind: 'route', name: 'pins' });
  assert.equal(parseName('live/s/a/b.json'), null);
  assert.equal(parseName(undefined), null);
  assert.equal(parseName(42), null);
});

// S1's far object (README "One list"): live/m/<machine>/s/<id>.json, the machine by the node's id rule and the id as a conversation's, and no other new name.
const FAR_OK = ['live/m/sigma/s/abc.json', 'live/m/a/s/A_b-9.json', 'live/m/mbp-2/s/' + 'x'.repeat(64) + '.json', 'live/m/' + 'a'.repeat(16) + '/s/abc.json'];
const FAR_NO = [
  'live/m/Sigma/s/abc.json', 'live/m/SIGMA/s/abc.json', 'live/m/1sigma/s/abc.json', 'live/m/-sigma/s/abc.json', 'live/m/' + 'a'.repeat(17) + '/s/abc.json', 'live/m//s/abc.json', 'live/m/sigma_x/s/abc.json',
  'live/m/sigma/n/abc.json', 'live/m/sigma/a/abc.json', 'live/m/sigma/index.json', 'live/m/sigma/s/index.json.x', 'live/m/sigma/s/abc.json/x', 'live/m/sigma/s/a/b.json', 'live/m/sigma/x/s/abc.json',
  'live/m/sigma/s/.json', 'live/m/sigma/s/' + 'x'.repeat(65) + '.json', 'live/m/sigma/s/a%2fb.json', 'live/m/sigma/s/..%2f..%2fx.json', 'live/m/../s/abc.json', 'live/m/./s/abc.json', 'live/m/sigma/s/../abc.json',
  'live/m/sigma/s/abc.json.enc', 'live/m/sigma/s/abc.html', 'live/m/sigma/s/a b.json', 'live/m/sigma/s/abc.json\n', 'live/m/sigma', 'live/m/', 'live/m', 'live/M/sigma/s/abc.json', 'm/sigma/s/abc.json', 'hosted/m/sigma/s/abc.json',
];
test('parseName reads one far name, S1\'s own, and no other new name', () => {
  for (const name of FAR_OK) assert.deepEqual(parseName(name), { kind: 'object', name: name.slice('live/'.length) }, name);
  for (const name of FAR_NO) assert.equal(parseName(name), null, JSON.stringify(name));
  assert.deepEqual(parseName('live/s/abc.json'), { kind: 'object', name: 's/abc.json' }, 'the names it served before are as they were');
  assert.deepEqual(parseName('live/index.json'), { kind: 'object', name: 'index.json' });
  assert.equal(parseName('live/m/index.json'), null);
});

test('a far object is read through the objects reader by its name, and a far name outside S1\'s rule never reaches any reader', async (t) => {
  const w = await world(t);
  const r = await w.ok('live/m/sigma/s/abc.json');
  assert.equal(r.status, 200);
  assert.deepEqual(r.body, { object: 'm/sigma/s/abc.json' });
  assert.equal((await w.ok('live/m/mars/s/abc.json')).status, 404, 'the reader holds none of that machine: not built');
  const before = w.reads.calls.length;
  for (const name of FAR_NO.filter((n) => !n.includes('..') && !/[\s]/.test(n))) assert.equal((await w.ok(name)).status, 404, name);
  assert.equal(w.reads.calls.length, before, 'no name outside the rule reached a reader');
});

test('a far conversation that cannot be had now is passed on as 503 with its peer_ code; no other 5xx is', async (t) => {
  const down = Object.assign(new Error('sigma-1 is not reachable'), { status: 503, code: 'peer_down' });
  const w = await world(t, { rec: { readers: { ...readers(), object() { return Promise.reject(down); }, pins() { throw Object.assign(new Error('odd'), { status: 503, code: 'down' }); } } } });
  const r = await w.ok('live/m/sigma/s/abc.json');
  assert.equal(r.status, 503);
  assert.deepEqual(r.body, { status: 'error', code: 'peer_down', message: 'sigma-1 is not reachable' });
  assert.equal((await w.ok('pins')).status, 500, 'a 503 whose code is not peer_ is a plain 500');
});

test('a reader that answers { bytes, cachedAt } gets the bytes served with x-peer-cached, and plain bytes get no such header', async (t) => {
  const w = await world(t, { rec: { readers: { ...readers(), object(name) { return Promise.resolve(name.startsWith('m/') ? { bytes: Buffer.from('{"far":1}'), cachedAt: 1796637600.4 } : Buffer.from('{"own":1}')); } } } });
  const far = await w.ok('live/m/sigma/s/abc.json');
  assert.equal(far.status, 200);
  assert.deepEqual(far.body, { far: 1 });
  assert.equal(far.headers['x-peer-cached'], '1796637600');
  const own = await w.ok('live/s/abc.json');
  assert.deepEqual(own.body, { own: 1 });
  assert.equal(own.headers['x-peer-cached'], undefined);
});
