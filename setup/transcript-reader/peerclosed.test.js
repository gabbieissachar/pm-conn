'use strict';

// node --test setup/transcript-reader/peerclosed.test.js
// The closed panes of a linked machine (README "Closed panes of a linked machine"): listed on the near page with their machine, opened again and closed by that machine's own node through
// the link. Whole nodes of the real api.js on unix sockets (peernode.js), reader.py stood in for, no TCP listener, no secret-looking file.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const { fullNode, cuttableLink } = require('./peernode');
const { A, B, C, turn, object, sha, until } = require('./peerkit');

const API = '/api/transcript-reader/';
const LIVE = '/setup/transcript-reader/out/live/index.json';
const D = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
const PANE = { id: B, label: 'beta', title: 'Beta work', herdr: 'work', at: 1796637000 };

const indexOf = (node) => path.join(node.outDir, 'live', 'index.json');
const readIndex = (node) => JSON.parse(fs.readFileSync(indexOf(node), 'utf8'));
const writeIndex = (node, change) => { const index = readIndex(node); change(index); index.as_of += 1; fs.writeFileSync(indexOf(node), JSON.stringify(index)); };
const listedIn = (node) => fs.readFileSync(path.join(node.outDir, 'sessions.txt'), 'utf8').split('\n').filter(Boolean);

// reader.py's `reopen` and `close`, as far as the page's files go: the reading list, the index's conversations and its closed panes.
function standInReader(node) {
  const calls = [];
  node.herdr.reader = async ([command, id]) => {
    calls.push(`${command} ${id}`);
    const listed = listedIn(node).filter((x) => x !== id);
    if (command === 'reopen') listed.push(id);
    fs.writeFileSync(path.join(node.outDir, 'sessions.txt'), listed.map((x) => x + '\n').join(''));
    writeIndex(node, (index) => {
      index.conversations = index.conversations.filter((c) => c.id !== id);
      index.closed = index.closed.filter((c) => c.id !== id);
      if (command === 'reopen') {
        const bytes = Buffer.from(JSON.stringify(object(id, [turn('again', 'reopened')])));
        fs.writeFileSync(path.join(node.outDir, 'live', 's', id + '.json'), bytes);
        index.conversations.push({ home: 'main', id, ids: [id], file: '', where: '', last: 1796637000, order: 1796637000, turns: 1, needs: 0, pane: null, reopened: true, object: `s/${id}.json`, stamp: sha(bytes) });
      } else index.closed.push({ ...PANE, id });
    });
    return { code: 0, stdout: '', stderr: '', timedOut: false, truncated: false };
  };
  return calls;
}

async function pair(t, { phone = null, env = {} } = {}) {
  const sigma = await fullNode(t, { id: 'sigma', label: 'sigma-1', tier: 'shared', session: A });
  // a log the node can read, for the session that is offered and for one that is not
  const logs = path.join(sigma.base, 'projects', '-home-lab');
  fs.mkdirSync(logs, { recursive: true });
  for (const id of [B, D]) fs.writeFileSync(path.join(logs, id + '.jsonl'), JSON.stringify({ type: 'user', timestamp: '2026-12-10T05:00:00.000Z', message: { role: 'user', content: 'hi' } }) + '\n');
  writeIndex(sigma, (index) => { index.closed = [PANE, { id: 'not-a-session-id', label: 'x', at: 1 }]; });
  const calls = standInReader(sigma);
  const relay = await cuttableLink(t, sigma.lane);
  const mac = await fullNode(t, { id: 'mac', label: 'The Mac', tier: 'private', session: C, phone, env, links: [{ id: 'sigma', label: 'sigma-1', tier: 'shared', kind: 'socket', socket: relay.socket }] });
  await until(() => mac.supervisor.machines()[0].status === 'up', { what: 'sigma to be up' });
  return { sigma, mac, relay, calls };
}
const page = async (node) => (await node.request(LIVE)).json;

test('a closed pane of sigma is offered with its machine, opened again on sigma and closed there', async (t) => {
  const { sigma, mac, calls } = await pair(t);
  await until(async () => (await page(mac)).closed.length === 1, { what: 'the closed pane to reach the Mac' });
  assert.deepEqual((await page(mac)).closed, [{ id: B, label: 'beta', title: 'Beta work', at: 1796637000, machine: 'sigma' }]);
  const onDisk = JSON.parse(fs.readFileSync(path.join(mac.outDir, 'peers', 'sigma', 'list.json'), 'utf8'));
  assert.deepEqual(onDisk.sessions.map((s) => s.id), [A]);
  assert.ok(!('closed' in onDisk), 'the Mac keeps no closed pane of sigma on disk');

  const opened = await mac.post(API + 'reopen', { session_id: B, machine: 'sigma' });
  assert.equal(opened.status, 200, opened.raw);
  assert.deepEqual(calls, [`reopen ${B}`]);
  // the answer comes after the list was read again: no wait
  const after = await page(mac);
  assert.deepEqual(after.conversations.filter((c) => c.id === B).map((c) => [c.machine, c.reopened]), [['sigma', true]]);
  assert.deepEqual(after.closed, []);
  assert.ok(!listedIn(mac).includes(B), 'the Mac lists nothing of its own');

  const shut = await mac.post(API + 'close', { session_id: B, machine: 'sigma' });
  assert.equal(shut.status, 200, shut.raw);
  assert.deepEqual(calls, [`reopen ${B}`, `close ${B}`]);
  const closed = await page(mac);
  assert.ok(!closed.conversations.some((c) => c.id === B));
  assert.deepEqual(closed.closed.map((c) => c.id), [B]);
  assert.ok(!listedIn(sigma).includes(B));
});

// The phone's rule for sigma's closed panes is the Mac's own: offered, opened and closed; read only, it looks and changes nothing.
test('a phone is offered sigma\'s closed pane, opens it on sigma and closes it there', async (t) => {
  const { mac, calls } = await pair(t, { phone: {} });
  const phoneList = async () => (await mac.phone.request(LIVE)).json;
  await until(async () => (await phoneList()).closed.length === 1, { what: 'the closed pane to reach the phone' });
  assert.deepEqual((await phoneList()).closed.map((c) => [c.id, c.machine]), [[B, 'sigma']]);
  const opened = await mac.phone.post(API + 'reopen', { session_id: B, machine: 'sigma' });
  assert.equal(opened.status, 200, opened.raw);
  const shut = await mac.phone.post(API + 'close', { session_id: B, machine: 'sigma' });
  assert.equal(shut.status, 200, shut.raw);
  assert.deepEqual(calls, [`reopen ${B}`, `close ${B}`]);
});

test('a phone set to read only is offered sigma\'s closed pane and can neither open nor close it', async (t) => {
  const { mac, relay, calls } = await pair(t, { phone: {}, env: { CONN_READER_PHONE_READONLY: '1' } });
  await until(async () => (await mac.phone.request(LIVE)).json.closed.length === 1, { what: 'the closed pane to reach the phone' });
  for (const route of ['reopen', 'close']) {
    const refused = await mac.phone.post(API + route, { session_id: B, machine: 'sigma' });
    assert.equal(refused.status, 403, refused.raw);
    assert.equal(refused.json.code, 'phone_read_only');
  }
  assert.deepEqual(relay.delivered, []);
  assert.deepEqual(calls, []);
});

test('sigma opens again only what it offers or lists, whatever the link asks; a bad request never crosses', async (t) => {
  const { mac, relay, calls } = await pair(t);
  const other = await mac.post(API + 'reopen', { session_id: D, machine: 'sigma' });
  assert.equal(other.status, 409, other.raw);
  assert.equal(other.json.code, 'not_closed');
  assert.deepEqual(calls, [], 'nothing ran on sigma');
  const crossed = relay.requests;
  for (const [body, status] of [[{ session_id: 'x', machine: 'sigma' }, 400], [{ session_id: B, machine: 'sigma', extra: 1 }, 400], [{ session_id: B, machine: 'nowhere' }, 404]]) {
    const refused = await mac.post(API + 'reopen', body);
    assert.equal(refused.status, status, refused.raw);
  }
  assert.equal(relay.requests, crossed, 'refused here');
});

test('a session sigma listed and dropped for its closed pane is kept again from the Mac, and only that', async (t) => {
  const { sigma, mac, calls } = await pair(t);
  fs.writeFileSync(path.join(sigma.outDir, 'dropped.txt'), D + '\n');

  const shut = await mac.post(API + 'close', { session_id: D, machine: 'sigma' });
  assert.equal(shut.status, 409, shut.raw);
  assert.equal(shut.json.code, 'not_listed');
  assert.deepEqual(calls, [], 'nothing ran on sigma');

  const kept = await mac.post(API + 'reopen', { session_id: D, machine: 'sigma' });
  assert.equal(kept.status, 200, kept.raw);
  assert.deepEqual(calls, [`reopen ${D}`]);
  assert.ok(listedIn(sigma).includes(D));
});

test('while sigma does not answer its closed panes are not offered and nothing is queued', async (t) => {
  const { mac, relay, calls } = await pair(t);
  await until(async () => (await page(mac)).closed.length === 1, { what: 'the closed pane to reach the Mac' });
  relay.cut();
  await until(() => mac.supervisor.machines()[0].status === 'down', { what: 'sigma to be down' });
  assert.deepEqual((await page(mac)).closed, []);
  const refused = await mac.post(API + 'reopen', { session_id: B, machine: 'sigma' });
  assert.equal(refused.status, 503, refused.raw);
  assert.equal(refused.json.code, 'peer_down');
  assert.deepEqual(calls, []);
});

test('the page offers Close for another machine\'s session only when that machine can take it', () => {
  const machines = new Function(fs.readFileSync(path.join(__dirname, 'prototype', 'machines.js'), 'utf8') + '\nreturn machines;')();
  const block = (extra) => [{ id: 'sigma', label: 'sigma-1', status: 'up', caps: ['closed'], ...extra }];
  const theirs = { machine: 'sigma' };
  assert.equal(machines.canList(block(), {}), true, 'this machine');
  assert.equal(machines.canList(block(), theirs), true);
  assert.equal(machines.canList(block({ status: 'down' }), theirs), false);
  assert.equal(machines.canList(block({ caps: ['send'] }), theirs), false, 'an older node');
  assert.equal(machines.machineOf(theirs), 'sigma');
  assert.equal(machines.machineOf(undefined), undefined);
});
