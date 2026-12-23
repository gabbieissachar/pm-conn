'use strict';

// node --test setup/transcript-reader/peerkept.test.js
// Slice S3, what a node keeps for its own sessions (README "Send and files across machines"): pins, stars and hidden messages are kept on the machine that owns the session and changed there through the link, the
// permission asks of Claude stay on their machine and are answered there, and the open asks of other machines have a place of their own beside the store's. Whole nodes of the real api.js on unix
// sockets (peernode.js), no TCP listener, no secret-looking file.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const { fullNode, cuttableLink } = require('./peernode');
const { A, C, turn, object, until } = require('./peerkit');

const API = '/api/transcript-reader/';
const KEY = 'u123456789ab:reply';

async function pair(t, { sigmaPermissions = false, macPermissions = false, macNow = null, sigmaPollMs, macSilenceMs } = {}) {
  const sigma = await fullNode(t, { id: 'sigma', label: 'sigma-1', tier: 'shared', session: A, permissions: sigmaPermissions, pollMs: sigmaPollMs, own: [{ id: A, object: object(A, [turn('hello from sigma', 'reply on sigma')]), order: 1796637600 }] });
  const relay = await cuttableLink(t, sigma.lane);
  const mac = await fullNode(t, { id: 'mac', label: 'The Mac', tier: 'private', session: C, permissions: macPermissions, now: macNow, silenceMs: macSilenceMs, own: [{ id: C, object: object(C, [turn('hello from the mac', 'reply on the mac')]), order: 1796637500 }],
    links: [{ id: 'sigma', label: 'sigma-1', tier: 'shared', kind: 'socket', socket: relay.socket }] });
  await until(() => mac.supervisor.machines()[0].status === 'up', { what: 'sigma to be up' });
  return { sigma, mac, relay };
}
const fileOf = (node, name) => path.join(node.base, name);
// What a build does when it writes the glance feed: the index is rewritten too, with a newer time (so the list's revision changes and the other machines read again).
const build = (node) => { const file = path.join(node.outDir, 'live', 'index.json'); const index = JSON.parse(fs.readFileSync(file, 'utf8')); index.as_of += 1; fs.writeFileSync(file, JSON.stringify(index)); };
const read = (file) => { try { return JSON.parse(fs.readFileSync(file, 'utf8')); } catch { return null; } };

test('a star on a sigma session is kept on sigma and changed there through the link; the Mac\'s own stars file never holds it', async (t) => {
  const { sigma, mac } = await pair(t);
  const starred = await mac.post(API + 'stars', { op: 'star', conv: A, machine: 'sigma' });
  assert.equal(starred.status, 200, starred.raw);
  assert.deepEqual(starred.json.stars.map((s) => [s.conv, s.machine]), [[A, 'sigma']]);
  assert.deepEqual(read(fileOf(sigma, 'stars.json')).stars.map((s) => s.conv), [A], 'kept on sigma');
  assert.equal((read(fileOf(mac, 'stars.json')) || { stars: [] }).stars.length, 0, 'not on the Mac');
  // a star of the Mac's own session sits beside it
  const own = await mac.post(API + 'stars', { op: 'star', conv: C });
  assert.deepEqual(own.json.stars.map((s) => [s.conv, s.machine || null]).sort(), [[A, 'sigma'], [C, null]].sort());
  assert.deepEqual(read(fileOf(mac, 'stars.json')).stars.map((s) => s.conv), [C]);
  // the list and the stamp the page polls carry both, and move when sigma's changes on its own
  const list = await mac.request(API + 'stars');
  assert.equal(list.json.stars.length, 2);
  const before = (await mac.request(API + 'state')).json.stamps.stars;
  assert.equal(before, list.json.rev, 'the stamp is the list\'s revision');
  await sigma.post(API + 'stars', { op: 'unstar', conv: A });
  await until(async () => (await mac.request(API + 'stars')).json.stars.length === 1, { what: 'the unstar on sigma to reach the Mac\'s list' });
  assert.notEqual((await mac.request(API + 'state')).json.stamps.stars, before);
  // unstar through the Mac goes to sigma too
  await mac.post(API + 'stars', { op: 'star', conv: A, machine: 'sigma' });
  const gone = await mac.post(API + 'stars', { op: 'unstar', conv: A, machine: 'sigma' });
  assert.deepEqual(gone.json.stars.map((s) => s.conv), [C]);
  assert.deepEqual(read(fileOf(sigma, 'stars.json')).stars, []);
});

test('a hide of a message of a sigma session is kept on sigma and shown again there through the link; the Mac\'s own hidden file never holds it', async (t) => {
  const { sigma, mac } = await pair(t);
  const hidden = await mac.post(API + 'hidden', { op: 'hide', key: KEY, conv: A, at: 1796637600, machine: 'sigma' });
  assert.equal(hidden.status, 200, hidden.raw);
  assert.deepEqual(hidden.json.hidden.map((h) => [h.key, h.conv, h.machine]), [[KEY, A, 'sigma']]);
  assert.deepEqual(read(fileOf(sigma, 'hidden.json')).hidden.map((h) => h.key), [KEY], 'kept on sigma');
  assert.equal((read(fileOf(mac, 'hidden.json')) || { hidden: [] }).hidden.length, 0, 'not on the Mac');
  // a hide of the Mac's own message sits beside it
  const own = await mac.post(API + 'hidden', { op: 'hide', key: 'u123456789ac:reply', conv: C, at: 1796637500 });
  assert.deepEqual(own.json.hidden.map((h) => [h.conv, h.machine || null]).sort(), [[A, 'sigma'], [C, null]].sort());
  const list = await mac.request(API + 'hidden');
  const before = (await mac.request(API + 'state')).json.stamps.hidden;
  assert.equal(before, list.json.rev, 'the stamp is the list\'s revision');
  // a change made on sigma's own page reaches the Mac's
  await sigma.post(API + 'hidden', { op: 'unhide', key: KEY });
  await until(async () => (await mac.request(API + 'hidden')).json.hidden.length === 1, { what: 'the unhide on sigma to reach the Mac\'s list' });
  assert.notEqual((await mac.request(API + 'state')).json.stamps.hidden, before);
  await sigma.post(API + 'hidden', { op: 'hide', key: KEY, conv: A, at: 1796637600 });
  await until(async () => (await mac.request(API + 'hidden')).json.hidden.length === 2, { what: 'the hide on sigma to reach the Mac\'s list' });
  const shown = await mac.post(API + 'hidden', { op: 'unhide', key: KEY, machine: 'sigma' });
  assert.deepEqual(shown.json.hidden.map((h) => h.conv), [C]);
  assert.deepEqual(read(fileOf(sigma, 'hidden.json')).hidden, []);
  const refused = await mac.post(API + 'hidden', { op: 'hide', key: 'not a key', conv: A, at: 1, machine: 'sigma' });
  assert.equal(refused.status, 400, 'sigma\'s own checks apply');
});

test('a pin on a message of a sigma session is kept on sigma', async (t) => {
  const { sigma, mac } = await pair(t);
  const pinned = await mac.post(API + 'pins', { op: 'pin', key: KEY, conv: A, at: 1796637600, machine: 'sigma' });
  assert.equal(pinned.status, 200, pinned.raw);
  assert.deepEqual(pinned.json.pins.map((p) => [p.key, p.conv, p.machine]), [[KEY, A, 'sigma']]);
  assert.deepEqual(read(fileOf(sigma, 'pins.json')).pins.map((p) => p.key), [KEY]);
  assert.equal((read(fileOf(mac, 'pins.json')) || { pins: [] }).pins.length, 0);
  const described = await mac.post(API + 'pins', { op: 'describe', key: KEY, description: 'the one to keep', machine: 'sigma' });
  assert.equal(described.json.pins[0].description, 'the one to keep');
  assert.equal(read(fileOf(sigma, 'pins.json')).pins[0].description, 'the one to keep');
  const refused = await mac.post(API + 'pins', { op: 'pin', key: 'not a key', conv: A, at: 1, machine: 'sigma' });
  assert.equal(refused.status, 400, 'sigma\'s own checks apply');
  await mac.post(API + 'pins', { op: 'unpin', key: KEY, machine: 'sigma' });
  assert.deepEqual(read(fileOf(sigma, 'pins.json')).pins, []);
});

test('the native app, which sends the token alone, is given this machine\'s own pins, stars, hidden messages and pinned folders and none of sigma\'s', async (t) => {
  const { sigma, mac } = await pair(t);
  const folder = (node) => { const dir = path.join(node.home, 'notes'); fs.mkdirSync(dir, { recursive: true }); return fs.realpathSync(dir); };
  const cases = [
    { route: 'pins', list: 'pins', file: 'pins.json', id: 'key', theirs: { op: 'pin', key: KEY, conv: A, at: 1796637600 }, mine: { op: 'pin', key: 'u123456789ac:reply', conv: A, at: 1796637600 } },
    { route: 'stars', list: 'stars', file: 'stars.json', id: 'conv', theirs: { op: 'star', conv: A }, mine: { op: 'star', conv: C } },
    { route: 'hidden', list: 'hidden', file: 'hidden.json', id: 'key', theirs: { op: 'hide', key: KEY, conv: A, at: 1796637600 }, mine: { op: 'hide', key: 'u123456789ac:reply', conv: C, at: 1796637500 } },
    { route: 'folder-pins', list: 'pins', file: 'folderpins.json', id: 'path', theirs: { op: 'add', path: folder(sigma) }, mine: { op: 'add', path: folder(mac) } },
  ];
  for (const { route, list, file, id, theirs, mine } of cases) {
    const shown = (answer) => { assert.equal(answer.status, 200, answer.raw); return answer.json[list].map((item) => [item[id], item.machine || null]).sort(); };
    const own = [[mine[id], null]], both = [[theirs[id], 'sigma'], [mine[id], null]].sort();
    assert.deepEqual(shown(await mac.post(API + route, { ...theirs, machine: 'sigma' })), [[theirs[id], 'sigma']], route);
    assert.deepEqual(shown(await mac.asApp(API + route, mine)), own, `${route}: a change of the app's`);
    const read1 = await mac.asApp(API + route);
    assert.deepEqual(shown(read1), own, `${route}: a read of the app's`);
    assert.equal(read1.json.rev, read(fileOf(mac, file)).rev, `${route}: the revision of this machine's own list`);
    assert.deepEqual(shown(await mac.request(API + route)), both, `${route}: a read of the page's`);
    assert.deepEqual(shown(await mac.post(API + route, mine)), both, `${route}: a change of the page's`);
  }
});

test('a sigma that does not answer cannot be starred or pinned for: it says so, and what it last said stays in the list', async (t) => {
  const { mac, relay } = await pair(t);
  await mac.post(API + 'stars', { op: 'star', conv: A, machine: 'sigma' });
  await until(async () => (await mac.request(API + 'stars')).json.stars.length === 1, { what: 'the star to be listed' });
  relay.cut();
  await until(() => mac.supervisor.machines()[0].status === 'down', { what: 'sigma to show as down' });
  const refused = await mac.post(API + 'stars', { op: 'unstar', conv: A, machine: 'sigma' });
  assert.equal(refused.status, 503);
  assert.equal(refused.json.code, 'peer_down');
  assert.deepEqual((await mac.request(API + 'stars')).json.stars.map((s) => s.conv), [A], 'what sigma last said stays');
  const hide = await mac.post(API + 'hidden', { op: 'hide', key: KEY, conv: A, at: 1796637600, machine: 'sigma' });
  assert.equal(hide.status, 503);
  assert.equal(hide.json.code, 'peer_down');
});

test('pinned folders: a folder of sigma is pinned on sigma, tagged in the merged list', async (t) => {
  const { sigma, mac } = await pair(t, {});
  fs.mkdirSync(path.join(sigma.home, 'notes'), { recursive: true });
  const real = path.join(fs.realpathSync(sigma.home), 'notes');
  const added = await mac.post(API + 'folder-pins', { op: 'add', path: real, machine: 'sigma' });
  assert.equal(added.status, 200, added.raw);
  assert.deepEqual(added.json.pins.map((p) => [p.path, p.machine]), [[real, 'sigma']]);
  assert.deepEqual(read(fileOf(sigma, 'folderpins.json')).pins.map((p) => p.path), [real]);
  const mine = (read(fileOf(mac, 'folderpins.json')) || { pins: [] }).pins;
  assert.equal(mine.length, 0);
  const listed = await mac.request(API + 'folder-pins');
  assert.equal(listed.json.pins[0].machine, 'sigma');
});

test('permission asks: a sigma ask is listed on the Mac\'s page with its machine and answered on sigma, by sigma\'s own checks', async (t) => {
  const { sigma, mac } = await pair(t, { sigmaPermissions: true });
  assert.equal((await mac.request(API + 'permissions')).status, 200, 'the Mac has no asks of its own on, sigma has: the route is there');
  // Sigma takes an ask only while a page is looking: the Mac's reading of its asks is what says so. The hook's call is made until it is held (a call nobody is looking at is answered "none" at once).
  const { call: pending } = await until(async () => {
    const call = sigma.api.permissions.ask({ hook_event_name: 'PermissionRequest', session_id: A, tool_name: 'Bash', tool_input: { command: 'ls /tmp' }, cwd: '/home/x', permission_mode: 'default' }, { onClose() {} });
    const held = await Promise.race([call.then(() => false), new Promise((resolve) => setTimeout(resolve, 80, true))]);
    return held ? { call } : false;   // wrapped: a promise returned from here would be waited for
  }, { what: 'sigma to take the ask (a page is looking)' });
  const listed = await until(async () => { const got = (await mac.request(API + 'permissions')).json; return got.asks.length && got; }, { what: 'the ask to reach the Mac' });
  assert.equal(listed.enabled, true);
  assert.equal(listed.write, true);
  const ask = listed.asks[0];
  assert.equal(ask.machine, 'sigma');
  assert.equal(ask.tool, 'Bash');
  assert.deepEqual(ask.input, { command: 'ls /tmp' });
  assert.equal(ask.state, 'open');
  const state = (await mac.request(API + 'state')).json;
  assert.deepEqual(state.permissions.open, { [A]: 1 }, 'the picker marks the session that is asking');
  // the answer names the digest of what the card showed; sigma checks it, and that its pane is at a prompt
  const stale = await mac.post(API + 'permission-answer', { id: ask.id, shown: 'f'.repeat(24), decision: 'allow', machine: 'sigma' });
  assert.equal(stale.status, 409); assert.equal(stale.json.code, 'changed');
  sigma.herdr.status = 'idle';
  const early = await mac.post(API + 'permission-answer', { id: ask.id, shown: ask.digest, decision: 'allow', machine: 'sigma' });
  assert.equal(early.status, 409, 'the pane is not at a prompt: nothing was answered');
  sigma.herdr.status = 'blocked';
  const answered = await mac.post(API + 'permission-answer', { id: ask.id, shown: ask.digest, decision: 'deny', machine: 'sigma' });
  assert.equal(answered.status, 200, answered.raw);
  assert.equal(answered.json.ask.state, 'denied');
  assert.equal(answered.json.ask.machine, 'sigma');
  assert.equal((await pending).decision, 'deny');
  await until(async () => (await mac.request(API + 'permissions')).json.asks[0].state === 'denied', { what: 'the record to say it was denied' });
  // without the machine the answer is the Mac's, which has no such ask
  assert.equal((await mac.post(API + 'permission-answer', { id: ask.id, shown: ask.digest, decision: 'allow' })).status, 404, 'the Mac\'s own asks are off');
});

test('the open asks of another machine are on their own route and file: not the open-asks route, not the glance feed, not the store; read marks are kept by this node', async (t) => {
  const { sigma, mac } = await pair(t);
  // sigma's build says session A has an open ask; the Mac's says session C has one
  const glance = (id, uid, line) => ({ version: 1, as_of: 1796637700, conversations: [{ id, ids: [id], home: 'main', where: '/x', last: 1796637600, open_asks: 1, ask: { at: 1796637650, uid, lines: [line], tags: ['Answer sheet · 2 questions'] } }] });
  fs.writeFileSync(path.join(sigma.outDir, 'glance.json'), JSON.stringify(glance(A, 'turn-sigma-1', 'Which one on sigma?')));
  fs.writeFileSync(path.join(mac.outDir, 'glance.json'), JSON.stringify(glance(C, 'turn-mac-1', 'Which one on the Mac?')));
  build(sigma);
  const asks = await until(async () => { const got = (await mac.request(API + 'peer-asks')).json; return got.asks.length && got; }, { what: 'sigma\'s ask to reach the Mac' });
  assert.equal(asks.source, 'peers');
  assert.deepEqual(asks.machines.map((m) => [m.id, m.status]), [['sigma', 'up']]);
  assert.equal(asks.asks.length, 1);
  const ask = asks.asks[0];
  assert.equal(ask.machine, 'sigma');
  assert.equal(ask.session, A);
  assert.equal(ask.message, 'turn-sigma-1');
  assert.deepEqual(ask.lines, ['Which one on sigma?']);
  assert.equal(ask.pane_id, 'w1:p1');
  assert.equal(ask.herdr, 'work');
  assert.equal(ask.key, ['sigma', 'work', 'w1:p1', 'turn-sigma-1'].join('\u001f'), 'the open-asks read key with the machine in front: never the key of an ask of this machine');
  // the Mac's own route answers for the Mac's own panes only, as it did
  const own = (await mac.request(API + 'open-asks')).json;
  assert.deepEqual(own.asks.map((a) => a.session), [C]);
  assert.equal(JSON.stringify(own).includes('sigma'), false);
  // the same answer is a file beside the page's own, owner-only, for a client that holds no page and no token
  const file = path.join(mac.outDir, 'peer-asks.json');
  await until(() => (read(file) || { asks: [] }).asks.length === 1, { what: 'the file to be written with the ask' });
  const onDisk = read(file);
  assert.equal(onDisk.asks.length, 1);
  assert.equal(onDisk.asks[0].machine, 'sigma');
  assert.equal(fs.statSync(file).mode & 0o777, 0o600);
  // a read mark of that ask is kept by this node, apart from every mark of the store
  const marked = await mac.post(API + 'peer-asks-mark', { key: ask.key, state: 'read' });
  assert.equal(marked.status, 200, marked.raw);
  assert.deepEqual(marked.json.marks.map((m) => [m.key, m.state]), [[ask.key, 'read']]);
  assert.equal(fs.statSync(path.join(mac.outDir, 'peer-asks-marks.json')).mode & 0o777, 0o600);
  assert.equal((await mac.post(API + 'peer-asks-mark', { key: 'mac\u001fwork\u001fw1:p1\u001fx', state: 'read' })).status, 200, 'a key is a machine\'s and then a pane\'s');
  for (const bad of [{ key: 'work\u001fw1:p1\u001fturn', state: 'read' }, { key: ask.key, state: 'maybe' }, { key: 7, state: 'read' }, { key: ask.key, state: 'read', extra: 1 }]) {
    assert.equal((await mac.post(API + 'peer-asks-mark', bad)).status, 400, JSON.stringify(bad));
  }
  assert.equal(fs.existsSync(path.join(mac.base, 'marks-spool')), false, 'nothing is dropped where the store would take it');
});

test('a sigma that goes down takes its asks out of the feed and says so; nothing of the Mac\'s changes', async (t) => {
  const { sigma, mac, relay } = await pair(t);
  fs.writeFileSync(path.join(sigma.outDir, 'glance.json'), JSON.stringify({ version: 1, as_of: 1796637700, conversations: [{ id: A, ids: [A], open_asks: 1, ask: { at: 1796637650, uid: 'turn-sigma-2', lines: ['x'], tags: [] } }] }));
  build(sigma);
  await until(async () => (await mac.request(API + 'peer-asks')).json.asks.length === 1, { what: 'the ask to arrive' });
  relay.cut();
  await until(() => mac.supervisor.machines()[0].status === 'down', { what: 'down' });
  const gone = (await mac.request(API + 'peer-asks')).json;
  assert.deepEqual(gone.asks, []);
  assert.equal(gone.machines[0].status, 'down');
  assert.ok(gone.machines[0].since > 0);
});

test('permission asks: a sigma ask this page cannot show whole is marked, and is not allowed from here', async (t) => {
  const { sigma, mac } = await pair(t, { sigmaPermissions: true });
  // A key with a space does not cross the link (peershape.js), while sigma's digest is of the whole input.
  const input = { command: 'ls /tmp', 'and then': 'remove the build folder' };
  const { call: pending } = await until(async () => {
    await mac.request(API + 'permissions');
    const call = sigma.api.permissions.ask({ hook_event_name: 'PermissionRequest', session_id: A, tool_name: 'Bash', tool_input: input, cwd: '/home/x', permission_mode: 'default' }, { onClose() {} });
    const held = await Promise.race([call.then(() => false), new Promise((resolve) => setTimeout(resolve, 80, true))]);
    return held ? { call } : false;
  }, { what: 'sigma to take the ask' });
  const ask = await until(async () => (await mac.request(API + 'permissions')).json.asks[0], { what: 'the ask to reach the Mac' });
  assert.deepEqual(ask.input, { command: 'ls /tmp' }, 'part of it is missing here');
  assert.equal(ask.partial, true, 'and the page is told so');
  sigma.herdr.status = 'blocked';
  const allowed = await mac.post(API + 'permission-answer', { id: ask.id, shown: ask.digest, decision: 'allow', machine: 'sigma' });
  assert.equal(allowed.status, 409, allowed.raw);
  assert.equal(allowed.json.code, 'not_whole');
  assert.match(allowed.json.message, /in the pane on sigma/i);
  const denied = await mac.post(API + 'permission-answer', { id: ask.id, shown: ask.digest, decision: 'deny', machine: 'sigma' });
  assert.equal(denied.status, 200, denied.raw);
  assert.equal((await pending).decision, 'deny', 'nothing was allowed; a deny still goes');
});

test('what sigma keeps about a session this node lists itself, or one sigma does not list, never reaches this node\'s conversations', async (t) => {
  // Sigma's list holds the Mac's own session id beside one of its own: the Mac shows that id from itself (peers.js merge).
  const sigma = await fullNode(t, { id: 'sigma', label: 'sigma-1', tier: 'shared', session: C, permissions: true, own: [{ id: A, object: object(A), order: 2 }, { id: C, object: object(C), order: 1 }] });
  const relay = await cuttableLink(t, sigma.lane);
  const mac = await fullNode(t, { id: 'mac', label: 'The Mac', tier: 'private', session: C, links: [{ id: 'sigma', label: 'sigma-1', tier: 'shared', kind: 'socket', socket: relay.socket }] });
  await until(() => mac.supervisor.machines()[0].status === 'up', { what: 'sigma to be up' });
  const unknown = 'dddddddd-4444-4444-8444-444444444444';
  fs.writeFileSync(fileOf(sigma, 'stars.json'), JSON.stringify({ version: 1, rev: 3, stars: [{ conv: C, starred: 3 }, { conv: unknown, starred: 2 }, { conv: A, starred: 1 }] }));
  const pin = (conv, key) => ({ key: `${key}:reply`, conv, at: 1796637600, pinned: 1796637600, description: 'from sigma' });
  fs.writeFileSync(fileOf(sigma, 'pins.json'), JSON.stringify({ version: 1, rev: 2, pins: [pin(C, 'u123456789ab'), pin(A, 'u123456789ac')] }));
  const hide = (conv, key) => ({ key: `${key}:reply`, conv, at: 1796637600, hidden: 1796637600 });
  fs.writeFileSync(fileOf(sigma, 'hidden.json'), JSON.stringify({ version: 1, rev: 2, hidden: [hide(C, 'u123456789ab'), hide(A, 'u123456789ac')] }));
  build(sigma);
  const stars = await until(async () => { const got = (await mac.request(API + 'stars')).json; return got.stars.some((s) => s.conv === A) && got; }, { what: 'sigma\'s stars to reach the Mac' });
  assert.deepEqual(stars.stars.map((s) => [s.conv, s.machine]), [[A, 'sigma']]);
  const pins = await until(async () => { const got = (await mac.request(API + 'pins')).json; return got.pins.length && got; }, { what: 'sigma\'s pins to reach the Mac' });
  assert.deepEqual(pins.pins.map((p) => [p.conv, p.machine]), [[A, 'sigma']]);
  const hidden = await until(async () => { const got = (await mac.request(API + 'hidden')).json; return got.hidden.length && got; }, { what: 'sigma\'s hidden messages to reach the Mac' });
  assert.deepEqual(hidden.hidden.map((h) => [h.conv, h.machine]), [[A, 'sigma']]);
  // the Mac's page is looking, so sigma holds the asks of both sessions
  const calls = [];
  for (const session of [C, A]) {
    calls.push(await until(async () => {
      await mac.request(API + 'permissions');
      const call = sigma.api.permissions.ask({ hook_event_name: 'PermissionRequest', session_id: session, tool_name: 'Bash', tool_input: { command: 'ls /tmp' }, cwd: '/home/x', permission_mode: 'default' }, { onClose() {} });
      const held = await Promise.race([call.then(() => false), new Promise((resolve) => setTimeout(resolve, 80, true))]);
      return held ? { call } : false;
    }, { what: 'sigma to take the ask' }));
  }
  const asks = await until(async () => { const got = (await mac.request(API + 'permissions')).json; return got.asks.some((a) => a.session === A) && got; }, { what: 'the asks to reach the Mac' });
  assert.deepEqual(asks.asks.map((a) => a.session), [A]);
  assert.deepEqual((await mac.request(API + 'permissions?session=' + C)).json.asks, []);
  assert.deepEqual((await mac.request(API + 'state')).json.permissions.open, { [A]: 1 });
});

test('permission asks: an answer whose reply is lost with the link is "not confirmed", not "not answered": sigma may have taken it', async (t) => {
  const { sigma, mac, relay } = await pair(t, { sigmaPermissions: true });
  const { call: pending } = await until(async () => {
    await mac.request(API + 'permissions');
    const call = sigma.api.permissions.ask({ hook_event_name: 'PermissionRequest', session_id: A, tool_name: 'Bash', tool_input: { command: 'ls /tmp' }, cwd: '/home/x', permission_mode: 'default' }, { onClose() {} });
    const held = await Promise.race([call.then(() => false), new Promise((resolve) => setTimeout(resolve, 80, true))]);
    return held ? { call } : false;
  }, { what: 'sigma to take the ask' });
  const ask = await until(async () => (await mac.request(API + 'permissions')).json.asks[0], { what: 'the ask to reach the Mac' });
  sigma.herdr.status = 'blocked';
  relay.cutAfterRequest();
  const answered = await mac.post(API + 'permission-answer', { id: ask.id, shown: ask.digest, decision: 'allow', machine: 'sigma' });
  assert.equal((await pending).decision, 'allow', 'sigma took it');
  assert.equal(answered.status, 504, answered.raw);
  assert.equal(answered.json.code, 'peer_unconfirmed');
  assert.equal(answered.json.message, 'Not confirmed: sigma-1 did not answer. The answer may have been taken: look at the pane.');
});

test('permission asks: with them on only on sigma, the Mac\'s page waits for a change and is not sent round in a loop', async (t) => {
  const { sigma, mac } = await pair(t, { sigmaPermissions: true });
  const first = (await mac.request(API + 'permissions')).json;
  const started = Date.now();
  const quiet = (await mac.request(API + `permissions?rev=${first.rev}&wait=700`)).json;
  assert.ok(Date.now() - started >= 600, `answered after ${Date.now() - started} ms with nothing new`);
  assert.equal(quiet.rev, first.rev);
  // an ask taken on sigma ends a longer wait at once
  const waiting = mac.request(API + `permissions?rev=${first.rev}&wait=25000`);
  const { call: pending } = await until(async () => {
    const call = sigma.api.permissions.ask({ hook_event_name: 'PermissionRequest', session_id: A, tool_name: 'Bash', tool_input: { command: 'ls /tmp' }, cwd: '/home/x', permission_mode: 'default' }, { onClose() {} });
    const held = await Promise.race([call.then(() => false), new Promise((resolve) => setTimeout(resolve, 80, true))]);
    return held ? { call } : false;
  }, { what: 'sigma to take the ask: the waiting page is looking' });
  const answered = (await waiting).json;
  assert.ok(Date.now() - started < 20000, 'the wait ended with the change');
  assert.equal(answered.asks.length, 1);
  assert.equal(answered.asks[0].machine, 'sigma');
  sigma.herdr.status = 'blocked';
  await mac.post(API + 'permission-answer', { id: answered.asks[0].id, shown: answered.asks[0].digest, decision: 'deny', machine: 'sigma' });
  await pending;
});

test('permission asks: a sigma that stops answering readings does not hold up the Mac\'s own list', async (t) => {
  const { mac, relay } = await pair(t, { sigmaPermissions: true, macPermissions: true });
  await until(async () => (await mac.request(API + 'permissions')).status === 200, { what: 'the list' });
  relay.stallReads = true;
  await new Promise((resolve) => setTimeout(resolve, 8500));   // long enough that the next look at the list reads sigma again
  const started = Date.now();
  assert.equal((await mac.request(API + 'permissions')).status, 200);
  assert.ok(Date.now() - started < 2000, `the list took ${Date.now() - started} ms`);
});

test('permission asks: an answer given while a reading of sigma is on its way is shown as answered when it returns', async (t) => {
  // sigma says rarely that something changed, so the Mac still holds the old revision when its answer comes back
  const { sigma, mac } = await pair(t, { sigmaPermissions: true, sigmaPollMs: 2000, macSilenceMs: 10000 });
  const { call: pending } = await until(async () => {
    await mac.request(API + 'permissions');
    const call = sigma.api.permissions.ask({ hook_event_name: 'PermissionRequest', session_id: A, tool_name: 'Bash', tool_input: { command: 'ls /tmp' }, cwd: '/home/x', permission_mode: 'default' }, { onClose() {} });
    const held = await Promise.race([call.then(() => false), new Promise((resolve) => setTimeout(resolve, 80, true))]);
    return held ? { call } : false;
  }, { what: 'sigma to take the ask' });
  const ask = await until(async () => (await mac.request(API + 'permissions')).json.asks[0], { what: 'the ask to reach the Mac' });
  const { read: readSigma, act } = mac.supervisor;
  let release, reading = false, acted = false;
  const held = new Promise((resolve) => { release = resolve; });
  mac.supervisor.read = async function (machine, name, options) { if (name === 'asks') { reading = true; await held; } return readSigma.call(this, machine, name, options); };
  mac.supervisor.act = async function (...args) { const answer = await act.apply(this, args); acted = true; return answer; };
  build(sigma);
  await until(() => reading, { what: 'a reading of sigma to start' });
  sigma.herdr.status = 'blocked';
  const answering = mac.post(API + 'permission-answer', { id: ask.id, shown: ask.digest, decision: 'deny', machine: 'sigma' });
  await until(() => acted, { what: 'sigma\'s answer to reach the Mac' });
  await new Promise((resolve) => setTimeout(resolve, 50));
  release();
  assert.equal((await answering).status, 200);
  assert.equal((await mac.request(API + 'permissions')).json.asks[0].state, 'denied');
  await pending;
});

// The Mac has read sigma's asks once and its next look at them is due (its clock is moved on), `breakReading` then makes that look end at once, and a page waits: how long the process was
// held up meanwhile says whether the node still answers anyone else.
async function waitWhenTheLookFails(t, breakReading) {
  let later = 0;
  const { sigma, mac, relay } = await pair(t, { sigmaPermissions: true, macPermissions: true, macNow: () => Date.now() + later });
  const { call: pending } = await until(async () => {
    await mac.request(API + 'permissions');
    const call = sigma.api.permissions.ask({ hook_event_name: 'PermissionRequest', session_id: A, tool_name: 'Bash', tool_input: { command: 'ls /tmp' }, cwd: '/home/x', permission_mode: 'default' }, { onClose() {} });
    const held = await Promise.race([call.then(() => false), new Promise((resolve) => setTimeout(resolve, 80, true))]);
    return held ? { call } : false;
  }, { what: 'sigma to take the ask' });
  const first = await until(async () => { const got = (await mac.request(API + 'permissions')).json; return got.asks.length && got; }, { what: 'the ask to reach the Mac' });
  await breakReading({ sigma, mac, relay });
  later = 9000;
  const started = Date.now();
  let last = started, stall = 0;
  const beat = () => { stall = Math.max(stall, Date.now() - last); last = Date.now(); };
  const tick = setInterval(beat, 20);
  const answered = await mac.request(API + `permissions?rev=${first.rev}&wait=1200`);
  clearInterval(tick);
  beat();
  assert.equal(answered.status, 200, answered.raw);
  assert.ok(Date.now() - started >= 1100, `the page waited ${Date.now() - started} ms`);
  assert.ok(stall < 600, `nothing else ran for ${stall} ms`);
  sigma.api.permissions.close();
  await pending;
}

test('permission asks: a page that waits while sigma is down does not hold up the Mac', async (t) => {
  await waitWhenTheLookFails(t, async ({ mac, relay }) => {
    relay.cut();
    await until(() => mac.supervisor.machines()[0].status === 'down', { what: 'sigma to be down' });
  });
});

test('permission asks: a reading that sigma fails at once is not sent again and again while a page waits', async (t) => {
  let looks = 0;
  await waitWhenTheLookFails(t, ({ sigma, mac }) => {
    assert.equal(mac.supervisor.machines()[0].status, 'up');
    sigma.api.permissions.list = () => { looks += 1; throw new Error('cannot be read'); };
  });
  assert.equal(looks, 1, 'one look in a wait shorter than the time between looks');
});

test('permission asks: a sigma that goes down is not counted as needing you', async (t) => {
  const { sigma, mac, relay } = await pair(t, { sigmaPermissions: true, macPermissions: true });
  const { call: pending } = await until(async () => {
    await mac.request(API + 'permissions');
    const call = sigma.api.permissions.ask({ hook_event_name: 'PermissionRequest', session_id: A, tool_name: 'Bash', tool_input: { command: 'ls /tmp' }, cwd: '/home/x', permission_mode: 'default' }, { onClose() {} });
    const held = await Promise.race([call.then(() => false), new Promise((resolve) => setTimeout(resolve, 80, true))]);
    return held ? { call } : false;
  }, { what: 'sigma to take the ask' });
  await until(async () => (await mac.request(API + 'state')).json.permissions.open[A] === 1, { what: 'the count to reach the Mac' });
  relay.cut();
  await until(() => mac.supervisor.machines()[0].status === 'down', { what: 'sigma to be down' });
  const state = (await mac.request(API + 'state')).json;
  assert.deepEqual(state.permissions ? state.permissions.open : {}, {}, 'nobody can answer it from here now');
  sigma.api.permissions.close();
  await pending;
});

test('the file of the other machines\' asks keeps a heartbeat at most 10 s old, also after it was just rewritten for a change', async (t) => {
  const { mac } = await pair(t);
  const file = path.join(mac.outDir, 'peer-asks.json');
  const beat = () => read(file)?.heartbeat_at;
  await until(() => beat(), { what: 'the file' });
  await new Promise((resolve) => setTimeout(resolve, 4000));
  // a mark rewrites the file between two ticks of its timer
  assert.equal((await mac.post(API + 'peer-asks-mark', { key: 'sigma\u001fwork\u001fw1:p1\u001fx', state: 'read' })).status, 200);
  const written = beat();
  await new Promise((resolve) => setTimeout(resolve, 7500));   // past the timer's tick
  assert.ok(beat() > written, `the heartbeat stayed at ${written} for over 7 s past a tick`);
});

test('permission asks: with asks off on the Mac, an ask of a sigma that goes down stays listed, to be drawn as unreachable', async (t) => {
  const { sigma, mac, relay } = await pair(t, { sigmaPermissions: true });
  const { call: pending } = await until(async () => {
    await mac.request(API + 'permissions');
    const call = sigma.api.permissions.ask({ hook_event_name: 'PermissionRequest', session_id: A, tool_name: 'Bash', tool_input: { command: 'ls /tmp' }, cwd: '/home/x', permission_mode: 'default' }, { onClose() {} });
    const held = await Promise.race([call.then(() => false), new Promise((resolve) => setTimeout(resolve, 80, true))]);
    return held ? { call } : false;
  }, { what: 'sigma to take the ask' });
  await until(async () => (await mac.request(API + 'permissions')).json.asks.length === 1, { what: 'the ask to reach the Mac' });
  relay.cut();
  await until(() => mac.supervisor.machines()[0].status === 'down', { what: 'sigma to be down' });
  const listed = await mac.request(API + 'permissions');
  assert.equal(listed.status, 200, listed.raw);
  assert.equal(listed.json.asks.length, 1, 'what sigma said last is still listed');
  const state = (await mac.request(API + 'state')).json;
  assert.deepEqual(state.permissions.open, {}, 'and counts for nothing');
  sigma.api.permissions.close();
  await pending;
});
