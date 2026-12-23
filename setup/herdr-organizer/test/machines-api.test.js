'use strict';

// node --test setup/herdr-organizer/test/machines-api.test.js
// The API's rules for a request that names another machine, driven in process with no TCP port (review findings 4 and 9 of S4). The other machine is a stand-in object that
// answers, or fails, the way peers.js's own peer does; the audit-line test alone runs the real peers.js against a second API on a unix socket in a private folder under /tmp.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const http = require('http');
const path = require('path');
const { startServer, directClient, tempTree, restartFixture } = require('./helpers');
const { PeerError, API_VERSION, createPeers } = require('../peers');

const MAC = { id: 'mac', label: 'Mac', tier: 'private' };
const WRITE = ['rollover-undo', { home: 'h1', file: 'rollover-off' }];
const READ = ['bundles', undefined];

// A peers object with one linked machine whose `run` is what the test says.
function peersWith(run) {
  const peer = {
    id: 'sigma', label: 'sigma-1', ssh: 'sigma', calls: [],
    view: () => ({ status: 'up', since: null, last_ok: null, reason: '' }),
    run: async (...args) => { peer.calls.push(args); return run(...args); },
    snapshot: () => null, keepSnapshot() {},
  };
  return { self: MAC, get: (id) => (id === 'sigma' ? peer : null), hello: () => ({ machine: MAC, api_version: 1, commit: 'a'.repeat(40), tool: 'herdr-organizer' }), view: () => ({ self: MAC, machines: [] }), peer };
}

async function withApi(run, options, body) {
  const tree = tempTree('herdr-organizer-machines-api-');
  const peers = peersWith(run);
  const server = await startServer({ noListen: true, peers, toolRoot: tree.mkdir('tools'), ...options });
  try { await body({ server, peers, peer: peers.peer, client: await directClient(server) }); } finally { await server.close(); tree.cleanup(); }
}

const BUNDLES = { status: 'ok', action: 'bundles', data: { generated_at: 'x', boot_time: 'y', bundles: [] } };

test('a write whose answer cannot be read is "unconfirmed", never a plain failure, because the far machine already ran it', async () => {
  const cases = {
    'not JSON': () => { throw new PeerError('invalid', 'sigma-1 answered something that is not JSON.'); },
    'over the cap': () => { throw new PeerError('invalid', 'The answer from sigma-1 is larger than the page accepts.'); },
    'a shape the boundary refuses': () => ({ http: 200, body: { status: 'ok', action: 'rollover-undo', data: { home: 'h1', label: 'x', file: 'f', removed: 'yes' } } }),
  };
  for (const [name, run] of Object.entries(cases)) {
    await withApi(run, {}, async ({ client, peer }) => {
      const answer = await client.post(...WRITE, 'sigma');
      assert.equal(answer.status, 504, name);
      assert.equal(answer.json.code, 'unconfirmed', name);
      assert.match(answer.json.message, /may or may not have been made/, name);
      assert.equal(peer.calls.length, 1, `${name}: sent once and never again`);
    });
  }
});

test('a read whose answer cannot be read is still a plain refusal', async () => {
  await withApi(() => { throw new PeerError('invalid', 'sigma-1 answered something that is not JSON.'); }, {}, async ({ client }) => {
    const answer = await client.post(...READ, 'sigma');
    assert.equal(answer.status, 502);
    assert.equal(answer.json.code, 'peer_invalid');
  });
  await withApi(() => ({ http: 200, body: { status: 'ok', action: 'bundles', data: { bundles: 'no' } } }), {}, async ({ client }) => {
    const answer = await client.post(...READ, 'sigma');
    assert.equal(answer.status, 502);
    assert.equal(answer.json.code, 'peer_invalid');
  });
});

test('a write whose answer is good is passed on, and a lost one is still unconfirmed', async () => {
  await withApi(() => ({ http: 200, body: { status: 'ok', action: 'rollover-undo', data: { home: 'h1', label: 'x', file: 'rollover-off', removed: true } } }), {}, async ({ client }) => {
    const answer = await client.post(...WRITE, 'sigma');
    assert.equal(answer.status, 200);
    assert.equal(answer.json.data.removed, true);
  });
  await withApi(() => { throw new PeerError('unconfirmed', 'no answer'); }, {}, async ({ client }) => {
    assert.equal((await client.post(...WRITE, 'sigma')).json.code, 'unconfirmed');
  });
  await withApi(() => BUNDLES.data && { http: 200, body: BUNDLES }, {}, async ({ client }) => {
    assert.equal((await client.post(...READ, 'sigma')).status, 200);
  });
});

test('the phone\'s address reaches another machine as the owner\'s own page does: a read and a change are forwarded, and what answers for this machine only stays so', async () => {
  const tree = tempTree('herdr-organizer-lane-');
  const peers = peersWith((action) => ({ http: 200, body: action === 'bundles' ? BUNDLES : { status: 'ok', action, data: { home: 'h1', label: 'x', file: 'rollover-off', removed: true } } }));
  // The made-up address and port stand for the listener; nothing is bound, and the sign-in record is a path that is never read in this test.
  const lane = { ip: '100.64.0.9', port: 40123, passcodeFile: tree.abs('lane/record') };
  const server = await startServer({ noListen: true, peers, toolRoot: tree.mkdir('tools'), tailnet: lane });
  try {
    const phone = await directClient(server, { host: '100.64.0.9:40123', listener: 'tailnet' });
    assert.ok(phone.token, 'the phone page got its token');
    for (const [name, params] of [READ, WRITE]) {
      const answer = await phone.post(name, params, 'sigma');
      assert.equal(answer.status, 200, answer.raw);
      assert.equal(answer.json.machine, 'sigma');
    }
    assert.deepEqual(peers.peer.calls.map(([name]) => name), ['bundles', 'rollover-undo']);
    assert.equal((await phone.post('account-switch-accounts', undefined, 'sigma')).json.code, 'local_only');
    assert.equal((await phone.post(...READ, 'elsewhere')).json.code, 'unknown_machine');
    assert.equal(peers.peer.calls.length, 2, 'neither refusal sent anything');
  } finally { await server.close(); tree.cleanup(); }
});

// The whole way with no TCP port: the real client of peers.js, and the other machine's own API on a unix socket in a private folder that its loopback dial is turned to.
test('a change the phone makes on another machine is marked "(phone)" in that machine\'s audit line, and one from the owner\'s own page is not', async (t) => {
  const tree = tempTree('herdr-organizer-lane-audit-');
  const folder = fs.mkdtempSync('/tmp/cn-');
  const socket = path.join(folder, 'o.sock');
  const sigma = { id: 'sigma', label: 'sigma-1', tier: 'shared' };
  const far = await startServer({ noListen: true, toolRoot: tree.mkdir('far-tools'), peers: createPeers({ self: sigma, commit: 'b'.repeat(40) }) });
  const forwarded = [];
  const listener = http.createServer((req, res) => {
    if (req.method === 'POST') forwarded.push(req.headers);
    if (!far.api.handle(req, res)) { res.writeHead(404); res.end(); }
  });
  await new Promise((resolve) => listener.listen(socket, resolve));
  const request = http.request;
  t.mock.method(http, 'request', (options, answered) => {
    assert.equal(options.port, far.port, 'only the forward is dialled');
    return request({ ...options, host: undefined, port: undefined, socketPath: socket }, answered);
  });
  const peers = createPeers({ self: MAC, commit: 'a'.repeat(40), toolRoot: tree.mkdir('tools'), links: [{ ...sigma, ssh: 'sigma', organizer_port: far.port }] });
  const lane = { ip: '100.64.0.9', port: 40123, passcodeFile: tree.abs('lane/record') };
  const near = await startServer({ noListen: true, peers, toolRoot: tree.abs('tools'), tailnet: lane });
  try {
    const phone = await directClient(near, { host: '100.64.0.9:40123', listener: 'tailnet' });
    const own = await directClient(near);
    for (const page of [phone, own]) {
      const answer = await page.post('rollover-stop', {}, 'sigma');
      assert.equal(answer.status, 200, answer.raw);
    }
    const audit = fs.readFileSync(path.join(far.scratch.tools, 'state', 'workspace-organizer', 'rollover-switches', 'audit.log'), 'utf8')
      .trim().split('\n').map((line) => JSON.parse(line)).filter((line) => line.phase === 'result');
    const page = `http://localhost:${far.port} via mac`;
    assert.deepEqual(audit.map((line) => line.origin), [`${page} (phone)`, page]);
    // A node that has not been updated reads only the from header, and it must still be the plain id it accepts.
    assert.deepEqual([...new Set(forwarded.map((headers) => headers['x-conn-forwarded-from']))], ['mac']);
  } finally {
    await near.close();
    await new Promise((resolve) => listener.close(resolve));
    await far.close();
    fs.rmdirSync(folder);
    tree.cleanup();
  }
});

test('the phone\'s address lists the linked machines by display name, with no ssh alias, no reason and not what is wrong with the links file', async () => {
  const tree = tempTree('herdr-organizer-lane-list-');
  const peers = peersWith(() => ({ http: 200, body: BUNDLES }));
  const HERE = { id: 'mac', label: 'Mac', tier: 'private', ssh: null, self: true, status: 'up', since: null, last_ok: null, reason: '', commit: 'a'.repeat(40), local_commit: 'a'.repeat(40), api_version: API_VERSION };
  const FAR = { id: 'sigma', label: 'sigma-1', tier: 'shared', ssh: 'sigma-alias', self: false, status: 'down', since: '2026-12-16T10:00:00.000Z', last_ok: null, reason: 'the forward is not open (bash setup/node/forward.sh open --host sigma-alias).', commit: 'b'.repeat(40), local_commit: null, api_version: API_VERSION };
  const FULL = { self: MAC, machines: [HERE, FAR], problems: ['links.json at /home/lab/.config/fleet/links.json has an entry that is not a plain alias.'] };
  const asked = [];
  peers.view = async (options) => { asked.push(options); return FULL; };
  const lane = { ip: '100.64.0.9', port: 40123, passcodeFile: tree.abs('lane/record') };
  const server = await startServer({ noListen: true, peers, toolRoot: tree.mkdir('tools'), tailnet: lane });
  try {
    const phone = await directClient(server, { host: '100.64.0.9:40123', listener: 'tailnet' });
    const listed = await phone.post('machines', { fresh: true });
    assert.equal(listed.status, 200, listed.raw);
    assert.deepEqual(listed.json.data, { ...FULL, machines: [HERE, { ...FAR, ssh: null, reason: '' }], problems: [] });
    assert.equal(listed.raw.includes('links.json'), false);
    assert.equal(listed.raw.includes('sigma-alias'), false);
    const loopback = await directClient(server);
    const full = await loopback.post('machines', { fresh: true });
    assert.deepEqual(full.json.data, FULL, 'the owner\'s own page gets the list as before');
    assert.deepEqual(asked, [{ fresh: true }, { fresh: true }]);
  } finally { await server.close(); tree.cleanup(); }
});

test('a forwarded action waits longer than the far adapter lets its tool run, so a slow answer is never taken for a machine that is down', async () => {
  const MIN = 60000;
  // The limits the far adapter puts on the tool call behind each action (identity check and seal 15 minutes, preflight 10, reconcile preview 5, archive-all preview 3,
  // cleanup preview 2 for each workspace, the context gauge that handoff-restart-command waits for 2, and the four calls in a row behind save-manual-identity: 15, 20, 60 and
  // 60 seconds); a share report runs one identity check per session, then a preflight.
  const far = [
    ['verify', { session: 'project-a' }, 15 * MIN],
    ['verify-apply', { session: 'project-a', confirm: 'apply:project-a' }, 15 * MIN],
    ['preflight', { sessions: ['project-a'] }, 10 * MIN],
    ['seal-bundle', { sessions: ['project-a'], confirm: 'seal:project-a' }, 15 * MIN],
    ['reconcile-preview', { bundle: 'bundle-1' }, 5 * MIN],
    ['archive-all-preview', { session: 'project-a' }, 3 * MIN],
    ['cleanup-preview', { session: 'project-a' }, 2 * MIN],
    ['handoff-restart-command', { panes: [] }, 2 * MIN],
    ['save-manual-identity', { session: 'project-a', pane_id: 'w1:p1', client: 'claude', session_id: '0f1e2d3c-4b5a-4968-8777-665544332211', confirm: 'manual-identity:project-a:w1:p1' }, (15 + 20 + 60 + 60) * 1000],
    ['share-report', { sessions: ['project-a'] }, 15 * MIN + 10 * MIN],
    ['share-report', { sessions: ['project-a', 'project-b'] }, 2 * 15 * MIN + 10 * MIN],
    ['share-report', { sessions: ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h'] }, 8 * 15 * MIN + 10 * MIN],
  ];
  await withApi(() => ({ http: 500, body: { status: 'error', code: 'failed', message: 'x' } }), {}, async ({ client, peer }) => {
    for (const [action, params, limit] of far) {
      peer.calls.length = 0;
      await client.post(action, params, 'sigma');
      assert.equal(peer.calls.length, 1, `${action} was forwarded once`);
      assert.ok(peer.calls[0][2].timeoutMs > limit, `${action} waits ${peer.calls[0][2].timeoutMs} ms for a tool that may run ${limit} ms`);
    }
    peer.calls.length = 0;
    await client.post(...READ, 'sigma');
    assert.ok(peer.calls[0][2].timeoutMs <= 5 * MIN, 'a quick read still gives up after a few minutes');
  });
});

test('a read whose request went out and got no answer says so, and is not described as never sent', async () => {
  await withApi(() => { throw new PeerError('unconfirmed', 'no answer'); }, {}, async ({ client }) => {
    const answer = await client.post(...READ, 'sigma');
    assert.equal(answer.status, 503);
    assert.equal(answer.json.code, 'machine_down');
    assert.match(answer.json.message, /did not answer after the request went out/);
    assert.equal(/Nothing was sent/.test(answer.json.message), false);
  });
  await withApi(() => { throw new PeerError('down', 'forward closed'); }, {}, async ({ client }) => {
    assert.match((await client.post(...READ, 'sigma')).json.message, /not reachable\. Nothing was sent to it\./);
  });
});

test('the account switch answers for this machine only: another machine is refused before anything is sent to it, and this machine still answers', async () => {
  const ok = (value) => ({ code: 0, stdout: JSON.stringify(value), stderr: '', timedOut: false, truncated: false });
  const handle = (file, args) => {
    if (file !== 'python3') return undefined;
    if (args.includes('--list-accounts')) return ok({ accounts: [{ name: 'personal', kind: 'personal' }] });
    return ok({ session_id: args[1], from: 'personal-2', to: 'personal', from_kind: 'personal', to_kind: 'personal', state: 'ready', files: 4, bytes: 10, new: 4, extend: 0, same: 0, problems: [], resume_command: 'x' });
  };
  const { tree, fake, root } = restartFixture({ handle });
  try {
    await withApi(() => { throw new Error('the account switch reached the other machine'); }, { runner: fake.runner, env: { CLAUDE_CONFIG_DIR: root } }, async ({ client, peer }) => {
      const asks = [['account-switch-accounts', undefined], ['account-switch-command', { panes: ['project-a|wX:p2|aaaaaaa2'], to: 'personal' }]];
      for (const [action, params] of asks) {
        const refused = await client.post(action, params, 'sigma');
        assert.equal(refused.status, 400, action);
        assert.equal(refused.json.code, 'local_only', action);
        assert.equal(peer.calls.length, 0, `${action}: nothing was sent to the other machine`);
        for (const machine of [undefined, 'mac']) {
          const here = await client.post(action, params, machine);
          assert.equal(here.status, 200, `${action} on ${machine || 'this machine'}: ${here.raw.slice(0, 200)}`);
        }
      }
      const command = await client.post(...asks[1]);
      assert.equal(command.json.data.ready.length, 1);
      assert.match(command.json.data.command, /--to personal --execute$/m);
      assert.equal(peer.calls.length, 0);
    });
  } finally { tree.cleanup(); }
});

test('nothing the phone\'s address answers about another machine names its ssh alias: the kept snapshot and every refusal', async () => {
  const tree = tempTree('herdr-organizer-lane-alias-');
  const HINT = 'Copy the current code there (bash setup/node/deploy.sh apply --host sigma-alias).';
  let kind = 'down';
  const peers = peersWith(() => { throw new PeerError(kind, HINT); });
  Object.assign(peers.peer, {
    ssh: 'sigma-alias',
    view: () => ({ status: kind === 'needs_update' ? 'needs_update' : 'down', since: '2026-12-16T10:00:00.000Z', last_ok: null, reason: HINT }),
    snapshot: () => ({ data: { workspaces: [] }, as_of: '2026-12-16T09:00:00.000Z' }),
  });
  const lane = { ip: '100.64.0.9', port: 40123, passcodeFile: tree.abs('lane/record') };
  const server = await startServer({ noListen: true, peers, toolRoot: tree.mkdir('tools'), tailnet: lane });
  try {
    const phone = await directClient(server, { host: '100.64.0.9:40123', listener: 'tailnet' });
    const loopback = await directClient(server);
    const cases = [['down', ['snapshot-data'], 200], ['down', READ, 503], ['needs_update', READ, 503], ['invalid', READ, 502], ['invalid', WRITE, 504], ['unconfirmed', WRITE, 504]];
    for (const [now, [name, params], status] of cases) {
      kind = now;
      const answer = await phone.post(name, params, 'sigma');
      assert.equal(answer.status, status, `${now} ${name}: ${answer.raw}`);
      assert.equal(answer.raw.includes('sigma-alias'), false, `${now} ${name}: ${answer.raw}`);
      assert.match(answer.raw, /sigma-1|"machine"/);
    }
    // The owner's own page keeps the alias and the command that names it
    kind = 'down';
    assert.equal((await loopback.post('snapshot-data', undefined, 'sigma')).json.data.machine.ssh, 'sigma-alias');
    kind = 'needs_update';
    assert.match((await loopback.post(...READ, 'sigma')).json.message, /--host sigma-alias/);
  } finally { await server.close(); tree.cleanup(); }
});
