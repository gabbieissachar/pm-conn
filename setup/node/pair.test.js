'use strict';

// node --test setup/node/pair.test.js
// Slice S1 of the multi-machine plan, run for real as two nodes on one machine: a node of a shared machine ("sigma": the peer lane on its own socket, a fake Herdr, its own fixture home) and a
// node of a private machine ("mac": links file to sigma, its own fixture home and fake Herdr), each started by node.sh from a stamped copy of setup/ in a lab (lab.js), the pages built by the real
// builder from made-up transcripts. What it proves, in the spec's words: one reader page shows both machines' sessions; cutting the link greys sigma and leaves the Mac untouched; stopping the Mac
// node leaves sigma's own page working. Neither node holds a TCP listener (every server is on a unix socket); the private lab only picks its two port numbers by binding 127.0.0.1:0 for an instant and closing it. Nothing outside the labs' own folders under /tmp, no secret-looking file.

const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('crypto');
const fs = require('fs');
const path = require('path');
const { makeLab } = require('./lab');
const { cuttableLink } = require('../transcript-reader/peernode');

const MAC_ID = 'dddddddd-4444-4444-8444-444444444444';
const SIGMA_ID = 'eeeeeeee-5555-4555-8555-555555555555';
const NAVIGATE = { 'sec-fetch-mode': 'navigate', 'sec-fetch-dest': 'document', 'sec-fetch-site': 'none' };
const LIVE = '/setup/transcript-reader/out/live/';
const until = async (check, { ms = 30000, what = 'the condition' } = {}) => {
  const end = Date.now() + ms;
  for (;;) {
    let value; try { value = await check(); } catch (error) { value = error; }
    if (value && !(value instanceof Error)) return value;
    if (Date.now() > end) throw new Error(`Timed out waiting for ${what}${value instanceof Error ? ': ' + value.message : ''}`);
    await new Promise((resolve) => setTimeout(resolve, 150));
  }
};

// A browser's view of a node: the page opened in a tab (it carries the token), then fetches with it.
async function browser(lab) {
  const { page, token } = await lab.readerToken(lab.readerPort);
  const headers = { 'x-transcript-reader-token': token, 'x-transcript-reader-machines': '1', 'sec-fetch-site': 'same-origin', 'sec-fetch-mode': 'cors', 'sec-fetch-dest': 'empty' };
  return { page, token, get: (target) => lab.request({ port: lab.readerPort, path: target, headers }) };
}

// Both nodes built and started. `transport` is the Mac's link: the far socket directly ("socket"), or an ssh through the stand-in ("ssh").
async function pair(t, { transport = 'socket' } = {}) {
  const sigma = await makeLab({ tier: 'shared', id: 'sigma', label: 'sigma-1', session: { id: SIGMA_ID, user: 'hello from sigma', reply: 'the reply on sigma' } });
  const mac = await makeLab({ tier: 'private', id: 'mac', label: 'The Mac', session: { id: MAC_ID, user: 'hello from the mac', reply: 'the reply on the mac' } });
  t.after(() => { mac.stop(); sigma.stop(); });
  for (const lab of [sigma, mac]) { const built = lab.build(); assert.equal(built.status, 0, built.stdout + built.stderr); }
  const link = transport === 'ssh'
    ? { id: 'sigma', label: 'sigma-1', tier: 'shared', ssh: 'sigma', dest: '~/workspace/conn' }
    : { id: 'sigma', label: 'sigma-1', tier: 'shared', socket: sigma.peerSocket };
  mac.setLinks([link]);
  if (transport === 'ssh') {
    const bin = path.join(mac.base, 'sshbin');
    fs.mkdirSync(bin);
    fs.writeFileSync(path.join(bin, 'ssh'), `#!/bin/sh\nexec ${JSON.stringify(process.execPath)} ${JSON.stringify(path.join(__dirname, 'fake-ssh.js'))} "$@"\n`, { mode: 0o755 });
    Object.assign(mac.env, { CONN_LINK_SSH: path.join(bin, 'ssh'), FAKE_SSH_PEER_SOCKET: sigma.peerSocket, FAKE_SSH_LOG: path.join(mac.base, 'ssh.log'), FAKE_SSH_CUT: path.join(mac.base, 'cut') });
  }
  const s = sigma.run('setup/node/node.sh', 'start'); assert.equal(s.status, 0, s.stdout + s.stderr);
  const m = mac.run('setup/node/node.sh', 'start'); assert.equal(m.status, 0, m.stdout + m.stderr);
  return { sigma, mac };
}

test('one reader page shows the Mac\'s and sigma\'s sessions: merged, tagged with their machine, sigma\'s conversation read through the link', async (t) => {
  const { sigma, mac } = await pair(t);
  const sigmaBrowser = await browser(sigma);
  const macBrowser = await browser(mac);
  // sigma on its own: its own session, no machines block, no links
  const alone = (await sigmaBrowser.get(LIVE + 'index.json')).json();
  assert.deepEqual(alone.conversations.map((c) => c.id), [SIGMA_ID]);
  assert.equal(alone.machines, undefined);
  // the Mac's page lists both, sigma's tagged
  const index = await until(async () => { const got = (await macBrowser.get(LIVE + 'index.json')).json(); return got.machines && got.machines.find((x) => x.id === 'sigma').status === 'up' && got; }, { what: 'the Mac\'s index to list sigma' });
  assert.deepEqual(index.conversations.map((c) => [c.id, c.machine || 'mac']).sort(), [[MAC_ID, 'mac'], [SIGMA_ID, 'sigma']].sort());
  assert.deepEqual(index.machines.map((x) => [x.id, x.label, x.tier, x.status, Boolean(x.self)]), [['mac', 'The Mac', 'private', 'up', true], ['sigma', 'sigma-1', 'shared', 'up', false]]);
  const foreign = index.conversations.find((c) => c.id === SIGMA_ID);
  assert.equal(foreign.object, `m/sigma/s/${SIGMA_ID}.json`);
  assert.equal(foreign.turns, 1);
  // its conversation, as the page is given it: sigma's turns, less what is not passed on
  const got = await macBrowser.get(LIVE + `m/sigma/s/${SIGMA_ID}.json`);
  assert.equal(got.status, 200);
  const sigmaOwn = JSON.parse(fs.readFileSync(path.join(sigma.root, 'setup', 'transcript-reader', 'out', 'live', 's', SIGMA_ID + '.json'), 'utf8'));
  const seen = got.json();
  assert.equal(seen.exchanges[0].input, 'hello from sigma');
  assert.equal(seen.exchanges[0].reply, 'the reply on sigma');
  assert.equal(seen.id, SIGMA_ID);
  assert.deepEqual(seen.documents, {}, 'the files a conversation names come through (none here), bound to their machine: slice S3');
  assert.deepEqual(seen.exchanges.map((e) => e.uid), sigmaOwn.exchanges.map((e) => e.uid));
  // the Mac's own session is served as ever, and sigma's pages stay sigma's
  assert.equal((await macBrowser.get(LIVE + `s/${MAC_ID}.json`)).json().exchanges[0].input, 'hello from the mac');
  assert.equal((await macBrowser.get(LIVE + `s/${SIGMA_ID}.json`)).status, 404, 'sigma\'s conversation is not a file of this node');
  assert.equal((await sigmaBrowser.get(LIVE + `s/${MAC_ID}.json`)).status, 404, 'and the Mac\'s is nowhere on sigma');
  // the page carries the policy of its own meta tag as a header, and the hash is of its one script
  const header = macBrowser.page.headers['content-security-policy'];
  const html = macBrowser.page.raw;
  const script = /<script>([\s\S]*?)<\/script>/.exec(html)[1];
  assert.match(header, /frame-ancestors 'none'$/);
  assert.equal(/script-src '(sha256-[^']+)'/.exec(header)[1], 'sha256-' + crypto.createHash('sha256').update(script).digest('base64'));
  assert.equal(/script-src[^;]*unsafe-(inline|eval)/.test(header), false);
  // the node serves no TCP: neither node holds a listener
  for (const lab of [sigma, mac]) assert.match(lab.run('setup/node/node.sh', 'status').stdout, /No TCP listener, no tailnet address\./);
});

test('cutting the link greys sigma and leaves the Mac untouched; the link comes back when sigma does', async (t) => {
  const { sigma, mac } = await pair(t);
  const macBrowser = await browser(mac);
  await until(async () => (await macBrowser.get(LIVE + 'index.json')).json().machines.find((x) => x.id === 'sigma').status === 'up', { what: 'sigma up' });
  assert.equal((await macBrowser.get(LIVE + `m/sigma/s/${SIGMA_ID}.json`)).status, 200, 'sigma\'s conversation opened once');
  const stopped = sigma.run('setup/node/node.sh', 'stop'); assert.equal(stopped.status, 0, stopped.stdout + stopped.stderr);
  const down = await until(async () => { const got = (await macBrowser.get(LIVE + 'index.json')).json(); return got.machines.find((x) => x.id === 'sigma').status === 'down' && got; }, { what: 'sigma to show as down' });
  const sigmaLine = down.machines.find((x) => x.id === 'sigma');
  assert.ok(sigmaLine.since > 0, 'since when');
  assert.match(sigmaLine.reason, /sigma-1/);
  assert.deepEqual(down.conversations.map((c) => c.id).sort(), [MAC_ID, SIGMA_ID].sort(), 'sigma\'s last list stays');
  // the Mac is untouched: its own page, state, conversation and organizer answer as before
  assert.equal(macBrowser.page.status, 200);
  assert.equal((await macBrowser.get('/api/transcript-reader/state')).status, 200);
  assert.equal((await macBrowser.get(LIVE + `s/${MAC_ID}.json`)).json().exchanges[0].reply, 'the reply on the mac');
  assert.equal((await mac.request({ port: mac.organizerPort, path: '/api/herdr-organizer/token', headers: { 'sec-fetch-site': 'same-origin' } })).status, 200);
  // what was opened reads from the node's cache, said as such; what was not says where it lives
  const kept = await macBrowser.get(LIVE + `m/sigma/s/${SIGMA_ID}.json`);
  assert.equal(kept.status, 200);
  assert.match(kept.headers['x-peer-cached'], /^\d+$/);
  // sigma comes back: no restart of the Mac
  const started = sigma.run('setup/node/node.sh', 'start'); assert.equal(started.status, 0, started.stdout + started.stderr);
  await until(async () => (await macBrowser.get(LIVE + 'index.json')).json().machines.find((x) => x.id === 'sigma').status === 'up', { ms: 40000, what: 'the link to come back' });
});

test('stopping the Mac node leaves sigma\'s own page working', async (t) => {
  const { sigma, mac } = await pair(t);
  const sigmaBrowser = await browser(sigma);
  const macBrowser = await browser(mac);
  await until(async () => (await macBrowser.get(LIVE + 'index.json')).json().machines.find((x) => x.id === 'sigma').status === 'up', { what: 'sigma up' });
  const stopped = mac.run('setup/node/node.sh', 'stop'); assert.equal(stopped.status, 0, stopped.stdout + stopped.stderr);
  assert.equal(fs.existsSync(mac.readerSocket), false, 'the Mac node is gone');
  const page = await sigma.request({ port: sigma.readerPort, path: LIVE + 'index.html', headers: NAVIGATE });
  assert.equal(page.status, 200);
  assert.equal((await sigmaBrowser.get(LIVE + 'index.json')).json().conversations[0].id, SIGMA_ID);
  assert.equal((await sigmaBrowser.get('/api/transcript-reader/state')).status, 200);
  assert.equal((await sigmaBrowser.get(LIVE + `s/${SIGMA_ID}.json`)).json().exchanges[0].reply, 'the reply on sigma');
  // and nothing on sigma knows the Mac: no link, no credential, no way in (sigma never dials)
  assert.equal(fs.existsSync(sigma.linksFile), false);
  assert.equal((await sigmaBrowser.get(LIVE + 'index.json')).json().machines, undefined);
});

test('the link rides ssh the way the spec fixes it: one forward to the far node\'s peer socket, and the page lists the same', async (t) => {
  const { sigma, mac } = await pair(t, { transport: 'ssh' });
  const macBrowser = await browser(mac);
  const index = await until(async () => { const got = (await macBrowser.get(LIVE + 'index.json')).json(); return got.machines.find((x) => x.id === 'sigma').status === 'up' && got; }, { what: 'the ssh link to come up' });
  assert.deepEqual(index.conversations.map((c) => c.id).sort(), [MAC_ID, SIGMA_ID].sort());
  assert.equal((await macBrowser.get(LIVE + `m/sigma/s/${SIGMA_ID}.json`)).json().exchanges[0].input, 'hello from sigma');
  const calls = fs.readFileSync(path.join(mac.base, 'ssh.log'), 'utf8').split('\n').filter(Boolean).map((line) => JSON.parse(line));
  assert.ok(calls.some((c) => c.command && /node\.sh paths$/.test(c.command)), 'asked where the peer socket is');
  const forward = calls.find((c) => c.forward);
  assert.ok(forward && forward.forward.endsWith(':' + sigma.peerSocket));
  assert.equal(calls.some((c) => (c.forward || '').startsWith('-R') || c.options.some((o) => /RemoteForward|ForwardAgent=yes/.test(o))), false);
  // stopping the Mac node ends the ssh it started
  mac.run('setup/node/node.sh', 'stop');
  await until(() => { try { process.kill(forward.pid, 0); return false; } catch { return true; } }, { what: 'the ssh to end with the node' });
});

test('a shared machine opens no link whatever its links file says, and a node with no machine id serves no peer lane', async (t) => {
  const sigma = await makeLab({ tier: 'shared', id: 'sigma', label: 'sigma-1', links: [{ id: 'mac', label: 'The Mac', tier: 'shared', socket: '/tmp/never.sock' }] });
  t.after(() => sigma.stop());
  const started = sigma.run('setup/node/node.sh', 'start'); assert.equal(started.status, 0, started.stdout + started.stderr);
  const log = fs.readFileSync(path.join(sigma.root, 'setup', 'transcript-reader', 'out', `server-${sigma.readerPort}.log`), 'utf8');
  assert.match(log, /Links: .* this machine is shared: a shared machine opens none/);
  assert.equal(/Links: mac/.test(log), false, 'no link was opened');
  assert.equal(fs.existsSync(sigma.peerSocket), true, 'its own peer lane is there for the private machines');
  sigma.stop();
  const bare = await makeLab({ tier: 'shared', id: 'sigma' });
  t.after(() => bare.stop());
  fs.writeFileSync(bare.machineFile, JSON.stringify({ tier: 'shared' }));
  const out = bare.run('setup/node/node.sh', 'start');
  assert.equal(out.status, 0, out.stdout + out.stderr);
  assert.match(out.stdout, /No machine id: this node serves no peer lane/);
  assert.equal(fs.existsSync(bare.peerSocket), false);
});

test('node.sh paths names the peer socket, and the doctor checks it like the others', async (t) => {
  const sigma = await makeLab({ tier: 'shared', id: 'sigma', label: 'sigma-1' });
  t.after(() => sigma.stop());
  assert.match(sigma.run('setup/node/node.sh', 'paths').stdout, new RegExp(`^peer_socket=${sigma.peerSocket}$`, 'm'));
  const started = sigma.run('setup/node/node.sh', 'start'); assert.equal(started.status, 0, started.stdout + started.stderr);
  const doctor = sigma.run('setup/node/node.sh', 'doctor');
  assert.match(doctor.stdout, /The peer lane socket .*peer\.sock is a socket, mode 600, owned by this account/);
  const reader = /The reader \(pid (\d+)\) holds no TCP listener/.exec(doctor.stdout);
  assert.ok(reader, doctor.stdout);
  assert.match(doctor.stdout, new RegExp(`The peer lane \\(pid ${reader[1]}\\) is the reader's process, judged above`));
  assert.equal(fs.lstatSync(sigma.peerSocket).mode & 0o777, 0o600);
});

// ---------------------------------------------------------------------------------------------------------------------------------------------------- slice S3: Send and files

// Two nodes as above, but the Mac's link goes through a relay that can be cut (peernode.js cuttableLink), and sigma's conversation names a file that exists in its home.
async function pairS3(t) {
  const sigma = await makeLab({ tier: 'shared', id: 'sigma', label: 'sigma-1', session: { id: SIGMA_ID, user: 'hello from sigma', reply: 'the reply on sigma' } });
  const mac = await makeLab({ tier: 'private', id: 'mac', label: 'The Mac', session: { id: MAC_ID, user: 'hello from the mac', reply: 'the reply on the mac' } });
  t.after(() => { mac.stop(); sigma.stop(); });
  fs.mkdirSync(path.join(sigma.home, 'notes'), { recursive: true });
  fs.writeFileSync(path.join(sigma.home, 'notes', 'plan.md'), '# the plan on sigma\n');
  const planPath = path.join(fs.realpathSync(sigma.home), 'notes', 'plan.md');
  const transcript = path.join(sigma.home, '.claude', 'projects', '-lab-alpha', SIGMA_ID + '.jsonl');
  fs.writeFileSync(transcript, [
    { type: 'user', message: { role: 'user', content: 'hello from sigma' }, timestamp: '2026-12-07T10:00:00.000Z', sessionId: SIGMA_ID, cwd: '/lab/alpha', uuid: 'u1' },
    { type: 'assistant', message: { role: 'assistant', content: [{ type: 'text', text: `the reply on sigma, with ${planPath} in it` }] }, timestamp: '2026-12-07T10:00:05.000Z', sessionId: SIGMA_ID, cwd: '/lab/alpha', uuid: 'a1' },
  ].map((line) => JSON.stringify(line)).join('\n') + '\n');
  for (const lab of [sigma, mac]) { const built = lab.build(); assert.equal(built.status, 0, built.stdout + built.stderr); }
  const relay = await cuttableLink(t, sigma.peerSocket);
  mac.setLinks([{ id: 'sigma', label: 'sigma-1', tier: 'shared', socket: relay.socket }]);
  for (const lab of [sigma, mac]) { const started = lab.run('setup/node/node.sh', 'start'); assert.equal(started.status, 0, started.stdout + started.stderr); }
  const macBrowser = await browser(mac);
  await until(async () => (await macBrowser.get(LIVE + 'index.json')).json().machines.find((x) => x.id === 'sigma').status === 'up', { what: 'sigma up' });
  const post = (target, body) => mac.request({ port: mac.readerPort, path: target, method: 'POST', body, headers: { 'x-transcript-reader-token': macBrowser.token, origin: `http://localhost:${mac.readerPort}`, 'sec-fetch-site': 'same-origin', 'sec-fetch-mode': 'cors', 'sec-fetch-dest': 'empty' } });
  const typed = (lab) => (fs.existsSync(lab.env.FAKE_HERDR_LOG) ? fs.readFileSync(lab.env.FAKE_HERDR_LOG, 'utf8').split('\n').filter((l) => l.startsWith('PROMPT ')) : []);
  return { sigma, mac, relay, macBrowser, post, typed, planPath };
}
const API = '/api/transcript-reader/';

test('S3: a message typed in the Mac\'s page lands in the sigma pane exactly once, also after a cut link and a retry (two real nodes, node.sh, fake Herdr each)', async (t) => {
  const { sigma, mac, relay, macBrowser, post, typed } = await pairS3(t);
  const body = (text, id) => ({ session_id: SIGMA_ID, text, machine: 'sigma', send_id: id });
  const first = await post(API + 'send', body('hello sigma', 'send-s3-pair-00000001'));
  assert.equal(first.status, 200, first.raw);
  assert.deepEqual(typed(sigma), ['PROMPT hello sigma']);
  assert.deepEqual(typed(mac), [], 'nothing was typed into a pane of the Mac');
  // the link is cut after the request reached sigma: not confirmed; sigma types it; the retry types nothing more
  relay.cutAfterRequest();
  const cut = await post(API + 'send', body('second message', 'send-s3-pair-00000002'));
  assert.equal(cut.status, 504, cut.raw);
  assert.equal(cut.json().code, 'peer_unconfirmed', cut.raw);
  await until(() => typed(sigma).length === 2, { what: 'sigma to type what it was sent' });
  relay.mend();
  await until(async () => (await macBrowser.get(LIVE + 'index.json')).json().machines.find((x) => x.id === 'sigma').status === 'up', { ms: 40000, what: 'the link to come back' });
  const retry = await post(API + 'send', body('second message', 'send-s3-pair-00000002'));
  assert.equal(retry.status, 200, retry.raw);
  assert.equal(retry.json().already, true);
  assert.deepEqual(typed(sigma), ['PROMPT hello sigma', 'PROMPT second message'], 'each message once');
  // sigma stopped: Send says so and nothing is queued
  sigma.run('setup/node/node.sh', 'stop');
  await until(async () => (await macBrowser.get(LIVE + 'index.json')).json().machines.find((x) => x.id === 'sigma').status === 'down', { what: 'sigma to show as down' });
  const down = await post(API + 'send', body('nobody home', 'send-s3-pair-00000003'));
  assert.equal(down.status, 503);
  assert.equal(down.json().code, 'peer_down');
  sigma.run('setup/node/node.sh', 'start');
  await until(async () => (await macBrowser.get(LIVE + 'index.json')).json().machines.find((x) => x.id === 'sigma').status === 'up', { ms: 40000, what: 'sigma to come back' });
  assert.deepEqual(typed(sigma), ['PROMPT hello sigma', 'PROMPT second message'], 'nothing waited to be delivered when it came back');
});

test('S3: a file a sigma conversation names opens sigma\'s file through the Mac\'s page, bound to sigma; the same id without the machine is not a file of the Mac', async (t) => {
  const { macBrowser, post, planPath } = await pairS3(t);
  const object = (await macBrowser.get(LIVE + `m/sigma/s/${SIGMA_ID}.json`)).json();
  const docs = Object.values(object.documents || {});
  const plan = docs.find((d) => d.path === planPath);
  assert.ok(plan, 'the builder listed sigma\'s file: ' + JSON.stringify(docs));
  assert.match(plan.id, /^sigma\.[0-9a-f]{10}$/);
  assert.equal(plan.machine, 'sigma');
  assert.ok(object.exchanges.some((e) => (e.documents || []).includes(plan.id)));
  const opened = await post(API + 'md-open', { id: plan.id });
  assert.equal(opened.status, 200, opened.raw);
  assert.equal(opened.json().text, '# the plan on sigma\n', opened.raw);
  const bare = await post(API + 'md-open', { id: plan.id.split('.')[1] });
  assert.equal(bare.status, 404, 'the Mac has no such file: nothing of sigma\'s is served for the bare id');
  const folder = await post(API + 'dir-list', { path: path.dirname(planPath), machine: 'sigma' });
  assert.equal(folder.status, 200, folder.raw);
  assert.deepEqual(folder.json().entries.map((e) => e.name), ['plan.md']);
});
