'use strict';

// node --test setup/transcript-reader/peers.test.js
// The peer lane (the far side) and the link supervisor (the near side) of README "One list", over real unix sockets and real HTTP: a far node made of the real lane over made-up
// lite-page objects (peerkit.js), and the supervisor that lists its sessions and reads its conversations. No TCP listener, no network, no secret-looking file.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const http = require('http');
const path = require('path');
const vm = require('vm');
const { spawn, spawnSync } = require('child_process');
const peers = require('./peers');
const shape = require('./peershape');
const { A, B, C, tmp, sha, turn, object, farNode, stubNode, until } = require('./peerkit');

const SELF = { id: 'mac', label: 'The Mac', tier: 'private' };
const link = (socket, extra = {}) => ({ id: 'sigma', label: 'sigma-1', tier: 'shared', kind: 'socket', socket, ...extra });
const FAST = { backoff: () => 40, silenceMs: 20000 };   // a stall of this process must not read as a silent machine; the test of the silence sets a short one
const BROWSER = { origin: 'http://localhost:8768', referer: 'http://localhost:8768/', 'sec-fetch-site': 'same-origin', 'sec-fetch-mode': 'cors', 'sec-fetch-dest': 'empty', 'sec-fetch-user': '?1' };

// One request to a unix socket, as a client of the lane makes it.
function get(socket, target, headers = {}, { method = 'GET' } = {}) {
  return new Promise((resolve, reject) => {
    const req = http.request({ socketPath: socket, path: target, method, headers: { host: 'peer', ...headers }, agent: false }, (res) => {
      const chunks = [];
      res.on('data', (c) => chunks.push(c));
      res.on('end', () => { const raw = Buffer.concat(chunks); resolve({ status: res.statusCode, headers: res.headers, raw, text: raw.toString('utf8'), json: () => JSON.parse(raw.toString('utf8')) }); });
    });
    req.on('error', reject);
    req.end();
  });
}
async function hello(far) { return (await get(far.socket, '/peer/v1/hello')).json(); }

// A supervisor linked to one far socket, started, stopped at the end of the test.
function linked(t, far, { links, outDir = tmp('near-'), extra = {} } = {}) {
  const supervisor = peers.create({ machine: SELF, links: links || [link(far.socket)], outDir, commit: 'a'.repeat(40), linkDir: tmp('lnk-'), ...FAST, ...extra });
  supervisor.start();
  t.after(() => supervisor.stop());
  return { supervisor, outDir };
}
const status = (supervisor, id = 'sigma') => supervisor.machines().find((m) => m.id === id);

// ------------------------------------------------------------------------------------------------------------------------------------------ the lane

test('hello hands out the machine, the version and a per-start token; nothing else is served without that token', async (t) => {
  const far = await farNode({ conversations: [{ id: A, object: object(A) }] });
  t.after(() => far.stop());
  const said = await hello(far);
  assert.equal(said.status, 'ok');
  assert.equal(said.api, shape.PEER_API);
  assert.deepEqual(said.machine, { id: 'sigma', label: 'sigma-1', tier: 'shared' });
  assert.equal(said.commit, 'f'.repeat(40));
  assert.match(said.token, /^[0-9a-f]{64}$/);
  for (const route of ['sessions', `sessions/${A}/turns`, 'stream']) {
    const refused = await get(far.socket, '/peer/v1/' + route);
    assert.equal(refused.status, 403, route);
    assert.equal(refused.json().code, 'bad_token');
    assert.equal((await get(far.socket, '/peer/v1/' + route, { 'x-peer-token': 'f'.repeat(64) })).status, 403, route + ' with a wrong token');
    assert.equal((await get(far.socket, '/peer/v1/' + route, { 'x-peer-token': 'short' })).status, 403, route + ' with a short token');
  }
  const ok = await get(far.socket, '/peer/v1/sessions', { 'x-peer-token': said.token });
  assert.equal(ok.status, 200);
  assert.equal(ok.headers['access-control-allow-origin'], undefined, 'no CORS header');
  assert.equal(ok.headers['set-cookie'], undefined, 'no cookie');
});

test('the lane refuses a browser\'s headers, any method but GET, and every path that is not its own', async (t) => {
  const far = await farNode();
  t.after(() => far.stop());
  const { token } = await hello(far);
  for (const [name, value] of Object.entries(BROWSER)) {
    const refused = await get(far.socket, '/peer/v1/hello', { [name]: value });
    assert.equal(refused.status, 403, name + ' on hello');
    assert.equal((await get(far.socket, '/peer/v1/sessions', { 'x-peer-token': token, [name]: value })).status, 403, name + ' with the token');
  }
  for (const method of ['POST', 'PUT', 'DELETE']) assert.equal((await get(far.socket, '/peer/v1/hello', {}, { method })).status, 405, method);
  for (const target of ['/', '/api/transcript-reader/state', '/setup/transcript-reader/out/live/index.html', '/peer/v2/hello', '/peer/v1/', '/peer/v1/unknown', '/peer/v1/../../api/transcript-reader/state', '/peer/v1/%2e%2e/%2e%2e/api/transcript-reader/state']) {
    const answer = await get(far.socket, target, { 'x-peer-token': token });
    assert.ok([403, 404].includes(answer.status), `${target} -> ${answer.status}`);
    assert.equal(/"token"/.test(answer.text), false, target + ' hands out no token');
  }
});

test('a conversation is served by the id of the node\'s own list and by nothing else: no path, no id it does not list', async (t) => {
  const far = await farNode({ conversations: [{ id: A, object: object(A) }] });
  t.after(() => far.stop());
  const { token } = await hello(far);
  const headers = { 'x-peer-token': token };
  const ok = await get(far.socket, `/peer/v1/sessions/${A}/turns`, headers);
  assert.equal(ok.status, 200);
  assert.equal(ok.headers['x-peer-stamp'], sha(ok.raw), 'the stamp names the bytes sent');
  assert.deepEqual(ok.json().exchanges[0].input, 'hello');
  // an id the list lacks, one that is not an id, a path, an encoded path
  fs.writeFileSync(path.join(far.outDir, 'live', 's', `${B}.json`), JSON.stringify(object(B)));   // an object on disk that the index does not list
  for (const id of [B, '..', '..%2F..%2Findex', 'index', encodeURIComponent('../index'), 'AAAAAAAA-1111-4111-8111-111111111111', `${A}%00`, `${A}/..`]) {
    const answer = await get(far.socket, `/peer/v1/sessions/${id}/turns`, headers);
    assert.equal(answer.status, 404, id);
  }
  assert.equal((await get(far.socket, `/peer/v1/sessions/${A}`, headers)).status, 404, 'no whole-session route in this version');
});

test('the list carries each session with the pane as Herdr shows it now, and its revision moves when a pane does', async (t) => {
  const far = await farNode({ conversations: [{ id: A, object: object(A) }, { id: B, object: object(B), pane: null }] });
  t.after(() => far.stop());
  const { token } = await hello(far);
  const headers = { 'x-peer-token': token };
  const first = (await get(far.socket, '/peer/v1/sessions', headers)).json();
  assert.equal(first.api, 1);
  assert.deepEqual(first.sessions.map((s) => s.id).sort(), [A, B].sort());
  const a = first.sessions.find((s) => s.id === A);
  assert.equal(a.pane.live, false, 'the build saw a pane that is not running now');
  assert.equal(a.stamp, sha(fs.readFileSync(path.join(far.outDir, 'live', 's', A + '.json'))));
  assert.equal(a.bytes, fs.statSync(path.join(far.outDir, 'live', 's', A + '.json')).size);
  assert.equal(first.sessions.find((s) => s.id === B).pane, null);
  far.panes = { [A]: { label: 'alpha', status: 'working', herdr: 'work' } };
  await new Promise((r) => setTimeout(r, 900));   // past the lane's short memory of its own list
  const second = (await get(far.socket, '/peer/v1/sessions', headers)).json();
  assert.equal(second.sessions.find((s) => s.id === A).pane.live, true);
  assert.equal(second.sessions.find((s) => s.id === A).pane.status, 'working');
  assert.notEqual(second.rev, first.rev);
});

test('the stream says hello, then list when the list changed, and ping when nothing did', async (t) => {
  const far = await farNode({ pollMs: 25, pingMs: 90 });
  t.after(() => far.stop());
  const { token } = await hello(far);
  const events = [];
  const req = http.request({ socketPath: far.socket, path: '/peer/v1/stream', headers: { host: 'peer', 'x-peer-token': token }, agent: false }, (res) => {
    assert.equal(res.statusCode, 200);
    assert.match(res.headers['content-type'], /text\/event-stream/);
    assert.equal(res.headers['content-encoding'], 'identity', 'a stream is never held in a compressor');
    let buf = '';
    res.setEncoding('utf8');
    res.on('data', (chunk) => { buf += chunk; let at; while ((at = buf.indexOf('\n\n')) >= 0) { events.push(buf.slice(0, at)); buf = buf.slice(at + 2); } });
  });
  req.end();
  t.after(() => req.destroy());
  await until(() => events.some((e) => e.startsWith('event: hello')), { what: 'the hello event' });
  await until(() => events.some((e) => e.startsWith('event: ping')), { what: 'a ping' });
  far.write([{ id: A, object: object(A, [turn('hello', 'hi there'), turn('more', 'and more')]) }]);
  await until(() => events.some((e) => e.startsWith('event: list')), { what: 'a list event after a build' });
  assert.match(events.find((e) => e.startsWith('event: list')), /"rev":"[0-9a-f]{16}"/);
  req.destroy();
  await until(() => far.lane && true, { what: 'the client to go' });
});

test('each stream client is told the revision it has not seen: a second client that opens after the list moved does not hide the change from the first', async (t) => {
  const far = await farNode({ pollMs: 2000, pingMs: 100000 });
  t.after(() => far.stop());
  const { token } = await hello(far);
  const listen = () => {
    const events = [];
    const req = http.request({ socketPath: far.socket, path: '/peer/v1/stream', headers: { host: 'peer', 'x-peer-token': token }, agent: false }, (res) => {
      let buf = '';
      res.setEncoding('utf8');
      res.on('data', (chunk) => { buf += chunk; let at; while ((at = buf.indexOf('\n\n')) >= 0) { events.push(buf.slice(0, at)); buf = buf.slice(at + 2); } });
    });
    req.end();
    t.after(() => req.destroy());
    return events;
  };
  const revOf = (events, name) => JSON.parse(events.find((e) => e.startsWith(`event: ${name}`)).split('\ndata: ')[1]).rev;
  const first = listen();
  await until(() => first.some((e) => e.startsWith('event: hello')), { what: 'the first client\'s hello' });
  const before = revOf(first, 'hello');
  far.write([{ id: A, object: object(A, [turn('hello', 'hi there'), turn('more', 'and more')]) }]);
  await new Promise((r) => setTimeout(r, 900));   // past the lane's short memory of its own list; the next poll is a second later
  const second = listen();
  await until(() => second.some((e) => e.startsWith('event: hello')), { what: 'the second client\'s hello' });
  const after = revOf(second, 'hello');
  assert.notEqual(after, before, 'the list had moved when the second client opened');
  await until(() => first.some((e) => e.startsWith('event: list')), { what: 'the first client to be told of the change', ms: 6000 });
  assert.equal(revOf(first, 'list'), after);
  assert.equal(second.some((e) => e.startsWith('event: list')), false, 'the second client had the new revision in its hello: nothing to repeat');
});

// ------------------------------------------------------------------------------------------------------------------------------------------ the link

test('a link lists the far machine\'s sessions beside the node\'s own, each tagged with its machine, and tells the page the machines it has', async (t) => {
  const far = await farNode({ conversations: [{ id: A, object: object(A), order: 1796637700 }, { id: B, object: object(B), order: 1796637500 }] });
  t.after(() => far.stop());
  const { supervisor } = linked(t, far);
  await until(() => status(supervisor).status === 'up', { what: 'the link to come up' });
  const own = { as_of: 1796637000, since: 1, conversations: [{ home: 'main', id: C, ids: [C], file: '/Users/x/c.jsonl', where: '/Users/x/c', last: 1796637600, order: 1796637600, turns: 3, needs: 0, pane: null, reopened: false, object: `s/${C}.json`, stamp: 'cafe' }], stars: [], documents: {} };
  const merged = supervisor.merge(own);
  assert.deepEqual(merged.conversations.map((c) => c.id), [A, C, B], 'newest activity first across machines');
  assert.deepEqual(merged.conversations.map((c) => c.machine), ['sigma', undefined, 'sigma']);
  const foreign = merged.conversations[0];
  assert.equal(foreign.object, `m/sigma/s/${A}.json`);
  assert.equal(foreign.stamp, sha(fs.readFileSync(path.join(far.outDir, 'live', 's', A + '.json'))), 'the far node\'s own stamp');
  assert.deepEqual(merged.machines.map((m) => [m.id, m.status]), [['mac', 'up'], ['sigma', 'up']]);
  assert.equal(merged.machines[0].self, true);
  assert.equal(merged.machines[1].label, 'sigma-1');
  assert.ok(merged.as_of >= supervisor.stamp(), 'the index carries the newer of the build and the last change of a link');
  assert.equal(merged.stars.length, 0, 'everything else of the index is as the build wrote it');
  assert.equal(own.conversations.length, 1, 'the index given is not changed');
});

test('a session id the node already lists is not listed twice, and says how many were left out', async (t) => {
  const far = await farNode({ conversations: [{ id: A, object: object(A) }, { id: B, object: object(B) }] });
  t.after(() => far.stop());
  const { supervisor } = linked(t, far);
  await until(() => status(supervisor).status === 'up');
  const merged = supervisor.merge({ as_of: 5, conversations: [{ home: 'main', id: A, ids: [A], file: '', where: '', last: 1796639999, order: 1796639999, turns: 1, needs: 0, pane: null, reopened: false, object: `s/${A}.json`, stamp: 'x' }] });
  assert.deepEqual(merged.conversations.map((c) => [c.id, c.machine]), [[A, undefined], [B, 'sigma']]);
  assert.equal(merged.machines.find((m) => m.id === 'sigma').shadowed, 1);
});

test('a conversation of the far machine is fetched once and then read from the cache by its stamp; a changed one is fetched again', async (t) => {
  const far = await farNode({ conversations: [{ id: A, object: object(A) }] });
  t.after(() => far.stop());
  const { supervisor, outDir } = linked(t, far);
  await until(() => status(supervisor).status === 'up');
  const turnsRequests = () => far.requests.filter((r) => r.includes('/turns')).length;
  const first = await supervisor.object('sigma', A);
  assert.equal(first.cached, false);
  assert.equal(JSON.parse(first.bytes).exchanges[0].input, 'hello');
  assert.equal(turnsRequests(), 1);
  const again = await supervisor.object('sigma', A);
  assert.equal(again.stamp, first.stamp);
  assert.equal(turnsRequests(), 1, 'the second read is the cache\'s');
  // held in out/peers/<machine>/s/, owner-only
  const dir = path.join(outDir, 'peers', 'sigma', 's');
  const [held, ...others] = fs.readdirSync(dir);
  assert.deepEqual(others, []);
  assert.match(held, new RegExp(`^${A}\\.${first.stamp}\\.v[0-9a-f]{8}\\.json$`), 'named for the far node\'s stamp and the shape that made it');
  assert.equal(fs.statSync(path.join(dir, held)).mode & 0o777, 0o600);
  assert.equal(fs.statSync(dir).mode & 0o077, 0);
  assert.equal(fs.statSync(path.join(outDir, 'peers', 'sigma')).mode & 0o077, 0);
  // the far conversation grows: its list entry gets a new stamp, and the next read fetches it
  far.write([{ id: A, object: object(A, [turn('hello', 'hi there'), turn('again', 'second reply')]) }]);
  await until(() => supervisor.entry('sigma', A).stamp !== first.stamp, { what: 'the new stamp to reach the list' });
  const next = await supervisor.object('sigma', A);
  assert.notEqual(next.stamp, first.stamp);
  assert.equal(JSON.parse(next.bytes).exchanges.length, 2);
  assert.equal(turnsRequests(), 2);
  // two readers at once make one request
  far.write([{ id: A, object: object(A, [turn('x', 'one'), turn('y', 'two'), turn('z', 'three')]) }]);
  await until(() => supervisor.entry('sigma', A).stamp !== next.stamp);
  await Promise.all([supervisor.object('sigma', A), supervisor.object('sigma', A), supervisor.object('sigma', A)]);
  assert.equal(turnsRequests(), 3);
});

test('a change on the far machine reaches the node as a change of the build stamp, so an open page takes it like a build', async (t) => {
  const far = await farNode();
  t.after(() => far.stop());
  const { supervisor } = linked(t, far);
  await until(() => status(supervisor).status === 'up');
  const seen = [];
  supervisor.onChange((id) => seen.push(id));
  const before = supervisor.stamp();
  far.panes = { [A]: { label: 'alpha', status: 'working', herdr: 'work' } };
  await until(() => supervisor.entry('sigma', A).pane.live === true, { what: 'the pane to show as running', ms: 6000 });
  assert.ok(supervisor.stamp() > before);
  assert.ok(seen.includes('sigma'));
});

test('a copy an older shape made is fetched again while its machine answers, and is still what is shown while it does not', async (t) => {
  const leader = { dir: '~/fm', board: '11111111-1111-4111-8111-111111111111', tasks: { 'fix-1': { title: 'Fix one', state: 'Queued' } } };
  const far = await farNode({ conversations: [{ id: A, object: object(A, undefined, { leader }) }] });
  t.after(() => far.stop());
  const { supervisor, outDir } = linked(t, far);
  await until(() => status(supervisor).status === 'up');
  const turnsRequests = () => far.requests.filter((r) => r.includes('/turns')).length;
  const first = await supervisor.object('sigma', A);
  assert.deepEqual(JSON.parse(first.bytes).leader, { dir: '~/fm', tasks: { 'fix-1': { title: 'Fix one', state: 'Queued' } } }, 'the task names reach the page, the far board does not');
  const dir = path.join(outDir, 'peers', 'sigma', 's');
  const held = () => path.join(dir, fs.readdirSync(dir)[0]);
  // the copy as a node before the shape had a version wrote it
  fs.renameSync(held(), path.join(dir, `${A}.${first.stamp}.json`));
  const again = await supervisor.object('sigma', A);
  assert.equal(again.cached, false);
  assert.equal(turnsRequests(), 2, 'asked for again although the far node\'s stamp is the same');
  await supervisor.object('sigma', A);
  assert.equal(turnsRequests(), 2, 'and kept');
  for (const name of fs.readdirSync(dir)) fs.unlinkSync(path.join(dir, name));
  fs.writeFileSync(path.join(dir, `${A}.${first.stamp}.v00000000.json`), first.bytes);
  await far.stop();
  await until(() => status(supervisor).status === 'down');
  const down = await supervisor.object('sigma', A);
  assert.equal(down.cached, true);
  assert.equal(down.stamp, first.stamp);
});

test('cutting the link greys the far machine and leaves the rest alone: its last list stays, an opened conversation reads from the cache, an unopened one says where it lives', async (t) => {
  const far = await farNode({ conversations: [{ id: A, object: object(A) }, { id: B, object: object(B) }] });
  t.after(() => far.stop());
  const { supervisor } = linked(t, far);
  await until(() => status(supervisor).status === 'up');
  await supervisor.object('sigma', A);                    // A was opened, B was not
  const downAt = Date.now() / 1000;
  await far.stop();
  await until(() => status(supervisor).status === 'down', { what: 'the machine to show as down' });
  const down = status(supervisor);
  assert.match(down.reason, /sigma-1/);
  assert.ok(down.since >= downAt - 1 && down.since <= Date.now() / 1000 + 1, 'since when');
  assert.equal(down.sessions, 2, 'the last list is kept');
  const merged = supervisor.merge({ as_of: 1, conversations: [] });
  assert.deepEqual(merged.conversations.map((c) => c.machine), ['sigma', 'sigma']);
  assert.equal(merged.machines.find((m) => m.id === 'sigma').status, 'down');
  const read = await supervisor.object('sigma', A);
  assert.equal(read.cached, true);
  assert.equal(JSON.parse(read.bytes).exchanges[0].input, 'hello');
  await assert.rejects(supervisor.object('sigma', B), (error) => error.status === 503 && error.code === 'down' && /lives on sigma-1, which is not reachable/.test(error.message));
});

test('a far machine that comes back is listed again with no restart; a node started while it is down greys the list it kept', async (t) => {
  const far = await farNode({ conversations: [{ id: A, object: object(A) }] });
  t.after(() => far.stop());
  const near = tmp('near-');
  const first = linked(t, far, { outDir: near });
  await until(() => status(first.supervisor).status === 'up');
  await far.stop();
  await until(() => status(first.supervisor).status === 'down');
  await far.start();
  await until(() => status(first.supervisor).status === 'up', { what: 'the link to come back', ms: 10000 });
  assert.equal(status(first.supervisor).reason, '');
  assert.equal(status(first.supervisor).since, null);
  // a second supervisor over the same cache, while the far node is down: nothing reachable, the kept list shown
  first.supervisor.stop();
  await far.stop();
  const second = peers.create({ machine: SELF, links: [link(far.socket)], outDir: near, linkDir: tmp('lnk-'), ...FAST });
  t.after(() => second.stop());
  assert.equal(second.machines()[0].sessions, 1, 'the list kept from the last run');
  assert.equal(second.machines()[0].status, 'down');
  second.start();
  await until(() => /not answering|cut|sigma-1/.test(second.machines()[0].reason), { what: 'a reason' });
  assert.equal(second.machines()[0].since, null, 'a node started while the machine is down never saw it stop answering');
});

test('a node restarted while the far machine is down says when the list it kept last changed, and never that the machine has been unreachable since then', async (t) => {
  const far = await farNode({ conversations: [{ id: A, object: object(A) }] });
  t.after(() => far.stop());
  const near = tmp('near-');
  const CHANGED = Date.UTC(2026, 11, 8, 9, 14) / 1000;   // the far list changes at 09:14 and does not change again
  const NOON = Date.UTC(2026, 11, 8, 12, 0) / 1000;
  const EVENING = Date.UTC(2026, 11, 8, 20, 5) / 1000;   // the Mac's reader restarts at 20:05, sigma having answered until about 20:00
  let clock = CHANGED;
  const first = linked(t, far, { outDir: near, extra: { now: () => clock * 1000 } });
  await until(() => status(first.supervisor).status === 'up');
  assert.equal(status(first.supervisor).listed_at, CHANGED);
  clock = NOON;
  await far.stop();
  await until(() => status(first.supervisor).status === 'down', { what: 'the machine to show as down' });
  assert.equal(status(first.supervisor).since, NOON, 'this run saw it stop at noon');
  await far.start();
  await until(() => status(first.supervisor).status === 'up', { what: 'the link to come back', ms: 10000 });
  assert.equal(status(first.supervisor).listed_at, CHANGED, 'the list was asked for again and had not changed: the time is when it changed, not when it was last asked');
  first.supervisor.stop();
  await far.stop();
  clock = EVENING;
  const second = peers.create({ machine: SELF, links: [link(far.socket)], outDir: near, linkDir: tmp('lnk-'), now: () => clock * 1000, ...FAST });
  t.after(() => second.stop());
  second.start();
  await until(() => /not answering|cut|sigma-1/.test(second.machines()[0].reason), { what: 'the first failure' });
  const down = second.machines()[0];
  assert.equal(down.status, 'down');
  assert.equal(down.since, null);
  assert.equal(down.listed_at, CHANGED);
  const page = vm.runInNewContext(fs.readFileSync(path.join(__dirname, 'prototype', 'machines.js'), 'utf8') + '\nmachines', { Intl, Date, Array, Boolean, String, JSON });
  const hhmm = (epoch) => new Intl.DateTimeFormat('en-GB', { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' }).format(new Date(epoch * 1000));
  const block = second.merge({ as_of: 1, conversations: [] }).machines;
  const words = page.lines(block)[0].text;
  assert.equal(words, `sigma-1 · not reachable · showing its list, last changed at ${hhmm(CHANGED)}`);
  assert.equal(words.includes(hhmm(EVENING)), false);
  assert.equal(/since/.test(words), false, 'no time is given for when it stopped answering');
  assert.equal(page.unknownWords(block, { machine: 'sigma' }), 'unknown');
});

test('a node restarted on the far side has a new token: the link asks hello again and carries on', async (t) => {
  const far = await farNode();
  t.after(() => far.stop());
  const { supervisor } = linked(t, far);
  await until(() => status(supervisor).status === 'up');
  const before = (await hello(far)).token;
  await far.stop();
  await far.start();
  assert.notEqual((await hello(far)).token, before);
  far.write([{ id: A, object: object(A, [turn('after', 'the restart')]) }]);
  await until(() => status(supervisor).status === 'up' && supervisor.entry('sigma', A).turns === 1 && supervisor.entry('sigma', A).stamp === sha(fs.readFileSync(path.join(far.outDir, 'live', 's', A + '.json'))), { what: 'the list after the restart', ms: 10000 });
  assert.equal(JSON.parse((await supervisor.object('sigma', A)).bytes).exchanges[0].input, 'after');
});

// ------------------------------------------------------------------------------------------------------------------------------------------ the version check and the identity check

test('a far node that speaks another version is listed as "needs update" with both commits, and none of its sessions is merged or read', async (t) => {
  const stub = await stubNode((req, res) => {
    res.writeHead(200, { 'content-type': 'application/json' });
    res.end(JSON.stringify({ status: 'ok', api: 2, machine: { id: 'sigma', label: 'sigma-1', tier: 'shared' }, commit: 'd'.repeat(40), started: 1, now: Date.now() / 1000, token: '1'.repeat(64) }));
  });
  t.after(() => stub.stop());
  const { supervisor } = linked(t, stub);
  await until(() => status(supervisor).status === 'needs_update', { what: 'needs update' });
  const m = status(supervisor);
  assert.equal(m.theirs.api, 2);
  assert.equal(m.theirs.commit, 'd'.repeat(40));
  assert.equal(m.mine.api, 1);
  assert.equal(m.mine.commit, 'a'.repeat(40));
  const merged = supervisor.merge({ as_of: 1, conversations: [] });
  assert.equal(merged.conversations.length, 0);
  assert.equal(merged.machines.find((x) => x.id === 'sigma').status, 'needs_update');
  await assert.rejects(supervisor.object('sigma', A), (error) => error.status === 503 && error.code === 'needs_update');
});

test('a node that is not the machine the link names, or is of another tier, is refused', async (t) => {
  for (const [machine, why] of [[{ id: 'mac', label: 'x', tier: 'shared' }, /"mac".*not "sigma"/], [{ id: 'sigma', label: 'x', tier: 'private' }, /"sigma" \(private\).*not "sigma" \(shared\)/]]) {
    const far = await farNode({ id: machine.id, tier: machine.tier });
    const { supervisor } = linked(t, far);
    await until(() => status(supervisor).status === 'down' && why.test(status(supervisor).reason), { what: 'the refusal ' + why });
    assert.equal(supervisor.machines()[0].sessions, 0);
    assert.equal(supervisor.merge({ as_of: 1, conversations: [] }).conversations.length, 0);
    supervisor.stop();
    await far.stop();
  }
});

test('a far node that stops speaking is down after the silence, and the link starts again', async (t) => {
  let streams = 0;
  const far = await farNode({ pingMs: 100000, pollMs: 100000 });   // nothing to say
  t.after(() => far.stop());
  const real = far.server.listeners('request')[0];
  far.server.removeAllListeners('request');
  far.server.on('request', (req, res) => { if (req.url.includes('stream')) { streams += 1; res.writeHead(200, { 'content-type': 'text/event-stream' }); res.write(streams === 1 ? 'event: hello\ndata: {"api":1}\n\n' : ': nothing\n\n'); return; } real(req, res); });
  const { supervisor } = linked(t, far, { extra: { silenceMs: 600 } });
  await until(() => status(supervisor).status === 'up');
  await until(() => status(supervisor).status === 'down' && /silent/.test(status(supervisor).reason), { what: 'the silence to be noticed', ms: 6000 });
  await until(() => streams >= 2, { what: 'the stream to be opened again', ms: 6000 });
});

test('a change on the far machine that lands after the link fetched the list and before its stream says hello is taken from the hello\'s revision, with no later list event and no reconnect', async (t) => {
  let streams = 0;
  const far = await farNode({ pollMs: 100000, pingMs: 100000 });   // the lane says nothing of its own
  t.after(() => far.stop());
  const real = far.server.listeners('request')[0];
  far.server.removeAllListeners('request');
  far.server.on('request', (req, res) => {
    if (!req.url.includes('stream')) { real(req, res); return; }
    streams += 1;
    far.write([{ id: A, object: object(A, [turn('hello', 'hi there'), turn('more', 'and more')]) }]);   // the list moves now, after the fetch the link just made
    setTimeout(() => real(req, res), 900);                                                              // past the lane's short memory of its own list: its hello then carries the new revision
  });
  const { supervisor } = linked(t, far);
  await until(() => status(supervisor).status === 'up' && supervisor.entry('sigma', A), { what: 'the first list' });
  await until(() => supervisor.entry('sigma', A).turns === 2, { what: 'the change that came with the hello', ms: 5000 });
  assert.equal(streams, 1, 'one stream: it was not a reconnect that showed it');
  assert.equal(status(supervisor).status, 'up');
});

// ------------------------------------------------------------------------------------------------------------------------------------------ the transport: ssh

const FAKE_SSH = path.join(__dirname, '..', 'node', 'fake-ssh.js');
function fakeSshBin() {
  const dir = tmp('bin-');
  const file = path.join(dir, 'ssh');
  fs.writeFileSync(file, `#!/bin/sh\nexec ${JSON.stringify(process.execPath)} ${JSON.stringify(FAKE_SSH)} "$@"\n`, { mode: 0o755 });
  return file;
}
const calls = (log) => fs.readFileSync(log, 'utf8').split('\n').filter(Boolean).map((line) => JSON.parse(line));
const alive = (pid) => { try { process.kill(pid, 0); return true; } catch { return false; } };

test('an ssh link asks the far node where its peer socket is, then keeps one ssh -L running with the options the spec fixes; it never asks for a reverse forward', async (t) => {
  const far = await farNode();
  t.after(() => far.stop());
  const work = tmp('sshw-');
  const log = path.join(work, 'calls.jsonl');
  const env = { FAKE_SSH_LOG: log, FAKE_SSH_PEER_SOCKET: far.socket, FAKE_SSH_CUT: path.join(work, 'cut') };
  Object.assign(process.env, env);
  t.after(() => { for (const key of Object.keys(env)) delete process.env[key]; });
  const linkDir = tmp('lnk-');
  const supervisor = peers.create({ machine: SELF, links: [{ id: 'sigma', label: 'sigma-1', tier: 'shared', kind: 'ssh', ssh: 'sigma', dest: '~/workspace/conn', ssh_config: '/etc/ssh/lab_config' }], outDir: tmp('near-'), linkDir, ssh: fakeSshBin(), ...FAST });
  supervisor.start();
  t.after(() => supervisor.stop());
  await until(() => status(supervisor).status === 'up', { what: 'the ssh link to come up' });
  const made = calls(log);
  const ask = made.find((c) => c.command);
  assert.equal(ask.alias, 'sigma');
  assert.equal(ask.command, 'bash ~/workspace/conn/setup/node/node.sh paths');
  assert.deepEqual(ask.config, '/etc/ssh/lab_config', 'another ssh config goes as -F');
  const tunnel = made.find((c) => c.forward);
  assert.ok(tunnel, 'one ssh -L');
  assert.match(tunnel.forward, new RegExp(`^${linkDir}/sigma\\.sock:${far.socket}$`));
  for (const required of ['BatchMode=yes', 'StrictHostKeyChecking=yes', 'ForwardAgent=no', 'ForwardX11=no', 'ExitOnForwardFailure=yes', 'ConnectTimeout=10', 'ServerAliveInterval=15', 'ServerAliveCountMax=3', 'ControlMaster=yes']) assert.ok(tunnel.options.includes(required), required);
  for (const required of ['BatchMode=yes', 'StrictHostKeyChecking=yes', 'ForwardAgent=no', 'ForwardX11=no', 'ConnectTimeout=10']) assert.ok(ask.options.includes(required), 'the question: ' + required);
  assert.ok(tunnel.N, '-N: no command is run on the far machine');
  for (const call of made) {
    assert.equal(call.options.concat(call.forward || '', call.command || '').some((value) => /^-R/.test(value) || /RemoteForward/.test(value)), false, 'never a reverse forward');
    assert.equal(call.options.some((o) => /ForwardAgent=yes/.test(o) || o === '-A'), false);
  }
  assert.equal(made.filter((c) => c.forward).length, 1, 'one connection');
  // the link works through it
  assert.equal((await supervisor.object('sigma', A)).cached, false);
  // owner-only: the folder of the local socket
  assert.equal(fs.statSync(linkDir).mode & 0o077, 0);
  // stopping the supervisor ends the ssh
  const pid = tunnel.pid;
  assert.ok(alive(pid));
  supervisor.stop();
  await until(() => !alive(pid), { what: 'the ssh to end' });
});

test('an ssh that cannot reach the host is down with its own words, and the link starts again when it can', async (t) => {
  const far = await farNode();
  t.after(() => far.stop());
  const work = tmp('sshw-');
  const cut = path.join(work, 'cut');
  const env = { FAKE_SSH_LOG: path.join(work, 'calls.jsonl'), FAKE_SSH_PEER_SOCKET: far.socket, FAKE_SSH_CUT: cut };
  Object.assign(process.env, env);
  t.after(() => { for (const key of Object.keys(env)) delete process.env[key]; });
  const supervisor = peers.create({ machine: SELF, links: [{ id: 'sigma', label: 'sigma-1', tier: 'shared', kind: 'ssh', ssh: 'sigma', dest: '~/workspace/conn' }], outDir: tmp('near-'), linkDir: tmp('lnk-'), ssh: fakeSshBin(), ...FAST });
  supervisor.start();
  t.after(() => supervisor.stop());
  await until(() => status(supervisor).status === 'up');
  fs.writeFileSync(cut, '');                                   // the connection drops, and every new one fails
  await until(() => status(supervisor).status === 'down', { what: 'the dropped connection', ms: 10000 });
  await until(() => /ssh to sigma failed: ssh: connect to host sigma port 22: Network is unreachable/.test(status(supervisor).reason), { what: 'the failure in its own words', ms: 10000 });
  assert.equal(supervisor.merge({ as_of: 1, conversations: [] }).machines.find((m) => m.id === 'sigma').status, 'down');
  fs.unlinkSync(cut);
  await until(() => status(supervisor).status === 'up', { what: 'the link to come back', ms: 15000 });
});

test('an ssh killed from outside, with no exit code and its socket left behind, is started again', async (t) => {
  const far = await farNode();
  t.after(() => far.stop());
  const work = tmp('sshw-');
  const log = path.join(work, 'calls.jsonl');
  const env = { FAKE_SSH_LOG: log, FAKE_SSH_PEER_SOCKET: far.socket, FAKE_SSH_CUT: path.join(work, 'cut') };
  Object.assign(process.env, env);
  t.after(() => { for (const key of Object.keys(env)) delete process.env[key]; });
  const supervisor = peers.create({ machine: SELF, links: [{ id: 'sigma', label: 'sigma-1', tier: 'shared', kind: 'ssh', ssh: 'sigma', dest: '~/workspace/conn' }], outDir: tmp('near-'), linkDir: tmp('lnk-'), ssh: fakeSshBin(), ...FAST });
  supervisor.start();
  t.after(() => supervisor.stop());
  await until(() => status(supervisor).status === 'up');
  const first = calls(log).find((c) => c.forward);
  process.kill(first.pid, 'SIGKILL');                              // not a clean end: no exit code, and the local socket file stays
  await until(() => status(supervisor).status === 'down', { what: 'the dead ssh to be noticed' });
  await until(() => status(supervisor).status === 'up' && calls(log).filter((c) => c.forward).length === 2, { what: 'a new ssh to carry the link', ms: 15000 });
  assert.notEqual(calls(log).filter((c) => c.forward)[1].pid, first.pid);
});

// A process that stands in for an ssh a node of an earlier run left behind: its command line carries `ssh`, `-N -L` and the words the link looks for, and nothing else of ssh.
function standInSsh(t, ...words) {
  const child = spawn(process.execPath, ['-e', 'setInterval(() => {}, 1000)', ...words], { stdio: 'ignore' });
  t.after(() => { try { child.kill('SIGKILL'); } catch { /* gone */ } });
  return child;
}
async function firstConnectWithPidFile(t, plant) {
  const far = await farNode();
  t.after(() => far.stop());
  const work = tmp('sshw-');
  const env = { FAKE_SSH_LOG: path.join(work, 'calls.jsonl'), FAKE_SSH_PEER_SOCKET: far.socket, FAKE_SSH_CUT: path.join(work, 'cut') };
  Object.assign(process.env, env);
  t.after(() => { for (const key of Object.keys(env)) delete process.env[key]; });
  const linkDir = tmp('lnk-');
  const left = plant({ local: path.join(linkDir, 'sigma.sock'), far: far.socket });
  fs.writeFileSync(path.join(linkDir, 'sigma.pid'), String(left.pid));
  const supervisor = peers.create({ machine: SELF, links: [{ id: 'sigma', label: 'sigma-1', tier: 'shared', kind: 'ssh', ssh: 'sigma', dest: '~/workspace/conn' }], outDir: tmp('near-'), linkDir, ssh: fakeSshBin(), ...FAST });
  supervisor.start();
  t.after(() => supervisor.stop());
  await until(() => status(supervisor).status === 'up', { what: 'the ssh link to come up' });
  return left;
}

test('an ssh that an earlier run of this node left behind (a node killed with no clean stop) is ended on the first connect of the next run', async (t) => {
  const orphan = await firstConnectWithPidFile(t, ({ local, far }) => standInSsh(t, 'ssh', '-N', '-L', `${local}:${far}`, 'sigma'));
  await until(() => orphan.signalCode === 'SIGTERM', { what: 'the old ssh to be ended', ms: 5000 });
});

test('the pid an earlier run left is ended only when it is an ssh of this link\'s own socket: an ssh of another socket under that number is left alone', async (t) => {
  const other = await firstConnectWithPidFile(t, () => standInSsh(t, 'ssh', '-N', '-L', '/tmp/not-this-link/other.sock:/tmp/not-this-link/peer.sock', 'other'));
  await new Promise((resolve) => setTimeout(resolve, 300));
  assert.equal(other.exitCode, null);
  assert.equal(other.signalCode, null);
  assert.ok(alive(other.pid), 'an ssh of another socket is not touched');
});

test('the ssh arguments are the spec\'s and quote nothing a link file could bend: alias, folder and socket are checked before they get here', () => {
  const spec = { ssh: 'sigma', dest: '~/workspace/conn' };
  const args = peers.tunnelArgs(spec, { local: '/tmp/l/sigma.sock', remote: '/home/n/.local/state/conn-node/peer.sock', control: '/tmp/l/sigma.ctl' });
  assert.deepEqual(args.slice(-5), ['-N', '-L', '/tmp/l/sigma.sock:/home/n/.local/state/conn-node/peer.sock', '--', 'sigma']);
  assert.equal(args.some((a) => /^-R|RemoteForward|ForwardAgent=yes/.test(a)), false);
  assert.deepEqual(peers.pathsArgs(spec).slice(-3), ['--', 'sigma', 'bash ~/workspace/conn/setup/node/node.sh paths']);
  assert.deepEqual(peers.pathsArgs({ ...spec, node_dir: '~/conn-s1-lab/node' }).slice(-3), ['--', 'sigma', 'CONN_NODE_DIR=~/conn-s1-lab/node bash ~/workspace/conn/setup/node/node.sh paths'], 'a second node on the far machine is asked about its own folder');
});

test('a refused or missing peer socket path from the far node is not forwarded to', async (t) => {
  const work = tmp('sshw-');
  const env = { FAKE_SSH_LOG: path.join(work, 'calls.jsonl'), FAKE_SSH_PEER_SOCKET: '', FAKE_SSH_CUT: path.join(work, 'cut') };
  Object.assign(process.env, env);
  t.after(() => { for (const key of Object.keys(env)) delete process.env[key]; });
  const supervisor = peers.create({ machine: SELF, links: [{ id: 'sigma', label: 'sigma-1', tier: 'shared', kind: 'ssh', ssh: 'sigma', dest: '~/workspace/conn' }], outDir: tmp('near-'), linkDir: tmp('lnk-'), ssh: fakeSshBin(), ...FAST });
  supervisor.start();
  t.after(() => supervisor.stop());
  await until(() => /no peer socket/.test(status(supervisor).reason), { what: 'the missing peer socket said' });
  assert.equal(calls(env.FAKE_SSH_LOG).filter((c) => c.forward).length, 0, 'no forward was made');
  Object.assign(process.env, { FAKE_SSH_PEER_SOCKET: '/home/x/../etc/evil.sock' });
  await new Promise((r) => setTimeout(r, 300));
  assert.equal(calls(env.FAKE_SSH_LOG).filter((c) => c.forward).length, 0, 'a path with a ".." is not forwarded to either');
});

test('the ssh argument lists, as the spec fixes them: one option set, the alias after `--`, never a reverse forward, and a link this module is not sure of is refused whole', () => {
  const spec = { id: 'sigma', label: 'sigma-1', tier: 'shared', kind: 'ssh', ssh: 'sigma', dest: '~/workspace/conn', node_dir: '~/n' };
  const lists = [peers.tunnelArgs(spec, { local: '/tmp/x/sigma.sock', remote: '/tmp/far.sock', control: '/tmp/x/sigma.ctl' }), peers.pathsArgs(spec)];
  for (const args of lists) {
    for (const required of ['BatchMode=yes', 'StrictHostKeyChecking=yes', 'ForwardAgent=no', 'ForwardX11=no', 'ConnectTimeout=10']) assert.ok(args.includes(required), required);
    assert.equal(args.some((a) => /^-R/.test(a) || /RemoteForward/.test(a) || a === '-A' || a === '-X' || a === '-Y'), false);
    const end = args.indexOf('--');
    assert.ok(end > 0, 'the end of the options is marked');
    assert.equal(args[end + 1], 'sigma', 'the alias follows it');
    assert.equal(args.slice(0, end).includes('sigma'), false, 'and nothing before it is the alias');
  }
  assert.equal(lists[1][lists[1].indexOf('--') + 2], 'CONN_NODE_DIR=~/n bash ~/workspace/conn/setup/node/node.sh paths');
  const base = { machine: SELF, outDir: tmp('near-'), linkDir: tmp('lnk-') };
  for (const bad of [{ dest: '-x' }, { dest: '~/x; id' }, { dest: '../x' }, { node_dir: '-x' }, { node_dir: '$(id)' }, { ssh: '-oProxyCommand=x' }, { ssh: 'a b' }, { id: 'Sigma' }, { tier: 'private' }, { ssh_config: 'relative' }]) {
    assert.throws(() => peers.create({ ...base, links: [{ ...spec, ...bad }] }), TypeError, JSON.stringify(bad));
  }
  assert.doesNotThrow(() => peers.create({ ...base, links: [spec, { id: 'lab', label: 'lab', tier: 'shared', kind: 'socket', socket: '/tmp/lab/peer.sock' }] }));
});
