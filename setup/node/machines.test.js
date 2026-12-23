'use strict';

// node --test setup/node/machines.test.js
// S4, end to end on one machine: The owner's organizer (a private lab) and another machine's organizer (a shared lab, on its unix socket, with the stand-in Herdr of
// lab.js), joined by what the owner's SSH forward is: a loopback port that carries bytes to the other machine's socket. The owner's organizer is started by its own
// script with a links file; the page's commands are run for real through a stand-in ssh that gives them to a shell the way sshd does. Nothing here touches a real Herdr,
// a real home or another machine, and no file made here is a credential.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const http = require('http');
const net = require('net');
const path = require('path');
const os = require('os');
const { execFileSync, spawn } = require('child_process');
const { makeLab, freePort, COMMIT } = require('./lab');
const { readMachine } = require('./machine');
const { bootPage } = require('../herdr-organizer/test/page-harness');

// Many of the suites need loopback TCP; a shared machine opens it only when told it is isolated (test.sh does).
const tcpAllowed = process.env.CONN_TEST_ALLOW_TCP === '1' || readMachine().tier !== 'shared';

// The owner's forward, as far as these tests need it: a local port whose connections are carried to the other machine's unix socket.
function forward(port, socket) {
  const open = new Set();
  const server = net.createServer((local) => {
    const far = net.connect(socket);
    open.add(local); open.add(far);
    local.pipe(far); far.pipe(local);
    const end = () => { local.destroy(); far.destroy(); open.delete(local); open.delete(far); };
    local.on('error', end); far.on('error', end); local.on('close', end); far.on('close', end);
  });
  return new Promise((resolve) => server.listen(port, '127.0.0.1', () => resolve({
    close: () => new Promise((done) => { for (const item of open) item.destroy(); server.close(done); }),
  })));
}

// The owner's organizer, over its own loopback port, the way its page talks to it.
function owner(port) {
  const base = { host: '127.0.0.1', port, headers: { host: `localhost:${port}` } };
  const get = (target) => new Promise((resolve, reject) => {
    http.get({ ...base, path: target }, (res) => { let raw = ''; res.setEncoding('utf8'); res.on('data', (c) => { raw += c; }); res.on('end', () => resolve({ status: res.statusCode, headers: res.headers, raw })); }).on('error', reject);
  });
  let token;
  const run = async (action, params, machine) => {
    if (!token) token = JSON.parse((await get('/api/herdr-organizer/token')).raw).token;
    const body = JSON.stringify({ action, ...(params === undefined ? {} : { params }), ...(machine ? { machine } : {}) });
    return new Promise((resolve, reject) => {
      const req = http.request({ ...base, method: 'POST', path: '/api/herdr-organizer/run', headers: { host: `localhost:${port}`, origin: `http://localhost:${port}`, 'content-type': 'application/json', 'content-length': Buffer.byteLength(body), 'x-herdr-organizer-token': token } }, (res) => {
        let raw = ''; res.setEncoding('utf8'); res.on('data', (c) => { raw += c; }); res.on('end', () => resolve({ status: res.statusCode, json: JSON.parse(raw) }));
      });
      req.on('error', reject);
      req.end(body);
    });
  };
  return { run, get };
}

// The two machines of these tests, started: sigma's organizer on its socket, the owner's on its own loopback port with a links file, and the forward between them. `prepare(sigma, mac)`
// runs before either starts, to put what a test needs into sigma's environment.
async function machines(t, prepare = () => {}) {
  const sigma = await makeLab({ tier: 'shared', id: 'sigma', label: 'sigma-1' });
  const mac = await makeLab({ tier: 'private', id: 'mac', label: 'Mac' });
  await prepare(sigma, mac);
  const proxy = await forward(sigma.organizerPort, sigma.organizerSocket);
  const live = { proxy };
  t.after(async () => { await live.proxy.close().catch(() => {}); for (const lab of [mac, sigma]) { lab.run('setup/organizer-serve.sh', '--port', String(lab.organizerPort), 'stop'); await lab.stop(); } });
  // sigma's organizer serves its socket and nothing else; the owner's links file names it, through the forward's port
  const sigmaStart = sigma.run('setup/organizer-serve.sh', '--port', String(sigma.organizerPort));
  assert.equal(sigmaStart.status, 0, sigmaStart.stdout + sigmaStart.stderr);
  assert.match(sigmaStart.stdout, /started on the socket/);
  const links = path.join(mac.base, 'links.json');
  fs.writeFileSync(links, JSON.stringify({ links: [{ id: 'sigma', label: 'sigma-1', tier: 'shared', ssh: 'sigma', organizer_port: sigma.organizerPort }] }));
  mac.env.CONN_LINKS_FILE = links;
  const macStart = mac.run('setup/organizer-serve.sh', '--port', String(mac.organizerPort));
  assert.equal(macStart.status, 0, macStart.stdout + macStart.stderr);
  return { sigma, mac, here: owner(mac.organizerPort), live, reopen: async () => { live.proxy = await forward(sigma.organizerPort, sigma.organizerSocket); } };
}

test('the owner\'s organizer lists, reads and drives another machine\'s organizer through the forward, and a command it copied for that machine runs there', { skip: tcpAllowed ? false : 'this machine is shared: the labs here need loopback TCP' }, async (t) => {
  const FIRST_ID = 'cccccccc-3333-4333-8333-333333333333';
  const SECOND_ID = 'bbbbbbbb-2222-4222-8222-222222222222';
  const { sigma, mac, here, live, reopen } = await machines(t, (sigma) => {
    // sigma's stand-in Herdr, in its richer form: one Claude pane that names its conversation, one that names none, each in a working folder that holds a transcript of its own
    const folders = {};
    for (const [name, id] of [['alpha', FIRST_ID], ['beta', SECOND_ID]]) {
      const dir = path.join(sigma.base, 'work', name);
      fs.mkdirSync(dir, { recursive: true });
      folders[name] = fs.realpathSync(dir);
      const store = path.join(sigma.home, '.claude', 'projects', '-' + folders[name].replace(/[^A-Za-z0-9]/g, '-'));
      fs.mkdirSync(store, { recursive: true });
      fs.writeFileSync(path.join(store, id + '.jsonl'), JSON.stringify({ type: 'user', message: { role: 'user', content: 'hello lab' }, timestamp: '2026-12-08T10:00:00.000Z', sessionId: id, cwd: folders[name], uuid: 'u-' + name }) + '\n');
    }
    sigma.env.FAKE_HERDR_SESSION = FIRST_ID;
    sigma.env.FAKE_HERDR_CWD = folders.alpha;
    sigma.env.FAKE_HERDR_SECOND_CWD = folders.beta;
  });

  // the machines: this one, and sigma, which answered a hello with its id, its tier and the commit of the code it runs
  const list = (await here.run('machines')).json.data;
  assert.deepEqual(list.self, { id: 'mac', label: 'Mac', tier: 'private' });
  assert.equal(list.machines[1].id, 'sigma');
  assert.equal(list.machines[1].status, 'up', JSON.stringify(list));
  assert.equal(list.machines[1].commit, COMMIT);
  assert.equal(list.machines[1].local_commit, COMMIT);
  assert.deepEqual(list.problems, []);

  // sigma's own Herdr sessions, read by the owner's organizer from sigma's; the owner's own organizer lists its own
  const sessions = (await here.run('sessions', undefined, 'sigma')).json;
  assert.equal(sessions.status, 'ok', JSON.stringify(sessions));
  assert.equal(sessions.machine, 'sigma');
  assert.ok(sessions.data.some((session) => session.name === 'work' && session.selectable), 'sigma lists its session');

  // a snapshot of sigma's session, taken by sigma's own tool and read back through the boundary: the tool path in it is sigma's, not the owner's
  assert.equal((await here.run('snapshot', { session: 'work' }, 'sigma')).json.status, 'ok');
  const snap = (await here.run('snapshot-data', undefined, 'sigma')).json.data;
  assert.equal(snap.machine.stale, false);
  assert.equal(snap.machine.id, 'sigma');
  assert.equal(snap.organizer_command, `python3 ${fs.realpathSync(sigma.root)}/setup/herdr/workspace-organizer.py`);
  assert.equal(snap.herdr_session, 'work', 'a snapshot of sigma\'s own session (the stand-in Herdr has no workspaces to list)');
  assert.ok(Array.isArray(snap.workspaces) && Array.isArray(snap.archives));

  // the identity check, its apply, a manual identity and a seal, all run by sigma's own tool on sigma's own stand-in Herdr: the pane that names its conversation is verified, the one
  // that names none is not, until a person sets it by hand (the page asks for a confirm token; sigma's organizer checks it again)
  const checked = (await here.run('verify', { session: 'work' }, 'sigma')).json;
  assert.equal(checked.status, 'ok', JSON.stringify(checked));
  assert.equal(checked.machine, 'sigma');
  assert.deepEqual(checked.data.rows.map((row) => [row.pane_id, row.verified]), [['w1:p1', true], ['w1:p2', false]], JSON.stringify(checked.data.rows));
  const applied = (await here.run('verify-apply', { session: 'work', confirm: 'apply:work' }, 'sigma')).json;
  assert.equal(applied.status, 'ok', JSON.stringify(applied));
  assert.equal(applied.data.written, 1);
  assert.equal(fs.existsSync(path.join(mac.root, 'setup', 'herdr', 'state', 'agent-session-registry.json')), false, 'nothing of it is on the owner\'s side');
  const manual = (await here.run('save-manual-identity', { session: 'work', pane_id: 'w1:p2', client: 'claude', session_id: SECOND_ID, confirm: 'save:w1:p2' }, 'sigma')).json;
  assert.equal(manual.status, 'ok', JSON.stringify(manual));
  assert.equal(manual.data.pane_id, 'w1:p2');
  assert.equal(manual.raw === undefined && JSON.stringify(manual).includes(SECOND_ID), false, 'only a masked form of the id comes back');
  // The manual identity went to sigma's registry (the folder matched the transcript's), and the check still reads the pane as it is: the identity is what a restart will use, which the
  // preflight confirms. The preflight and the seal need Herdr's own API socket, which a stand-in on the command line cannot serve: they are proved against the real adapter in
  // the organizer's own tests, and on a real Herdr only (README, "Not proved here").
  assert.equal(manual.data.folder_confirmed, 'match');
  assert.match(manual.data.masked_id, /^bbbb.*2222$/);
  const again = (await here.run('verify', { session: 'work' }, 'sigma')).json;
  assert.deepEqual(again.data.rows.map((row) => [row.pane_id, row.verified]), [['w1:p1', true], ['w1:p2', false]]);
  // the Herdr stand-ins: sigma's was asked to read, the owner's was not asked a thing about sigma's session
  const sigmaAsked = fs.readFileSync(sigma.env.FAKE_HERDR_LOG, 'utf8');
  assert.match(sigmaAsked, /CALL .*work/);
  assert.equal(/PROMPT|session (start|stop|delete)/.test(sigmaAsked), false);

  // the page of the owner draws commands for sigma as ssh calls, and one of them, pasted into a terminal, reaches sigma's tool as sigma's login shell runs it
  const view = await bootPage({ routes: { machines: () => list, sessions: () => sessions.data, bundles: { generated_at: 't', boot_time: 't', bundles: [] }, 'snapshot-data': () => snap } });
  await view.page.selectMachine('sigma');
  await view.settle(); await view.settle();
  view.show('workspaces');
  const archiveAll = view.page.onMachine(`${snap.organizer_command} --session work archive-all`);
  assert.match(archiveAll, /^ssh sigma 'exec "\$SHELL" -lc '/);
  const bin = path.join(mac.base, 'ssh-bin');
  fs.mkdirSync(bin);
  fs.writeFileSync(path.join(bin, 'ssh'), '#!/bin/sh\nwhile [ "$1" = "-t" ]; do shift; done\nshift\nexec /bin/sh -c "$*"\n', { mode: 0o755 });
  // sigma's login shell: one whose profile has put the machine's own tools on PATH (here: the stand-in Herdr, as ~/.profile puts ~/.local/bin on the real one), then runs the command
  fs.writeFileSync(path.join(bin, 'login-shell'), '#!/bin/sh\n[ "$1" = "-lc" ] || exit 2\nexec /bin/sh -c "$2"\n', { mode: 0o755 });
  // what sshd would run on sigma: sigma's environment (its PATH, its stand-in Herdr), not the owner's
  const output = execFileSync('sh', ['-c', archiveAll], { env: { ...sigma.env, PATH: `${bin}:${sigma.env.PATH}`, SHELL: path.join(bin, 'login-shell') }, cwd: sigma.root, encoding: 'utf8', timeout: 60000 });
  assert.match(output, /work|archive|workspace/i, output.slice(0, 200));
  assert.match(fs.readFileSync(sigma.env.FAKE_HERDR_LOG, 'utf8'), /CALL .*work/, 'it reached sigma\'s Herdr stand-in');

  // The owner's own sessions are its own: the same action without a machine is answered by the owner's organizer and its own stand-in
  const own = (await here.run('sessions')).json;
  assert.equal(own.status, 'ok');
  assert.equal(own.machine, undefined);
  assert.equal(/sigma/.test(fs.readFileSync(mac.env.FAKE_HERDR_LOG, 'utf8')), false);

  // the forward is cut: sigma is down, with why; nothing is queued; the last snapshot is still shown, marked; the owner's own organizer is untouched
  await live.proxy.close();
  const down = (await here.run('sessions', undefined, 'sigma')).json;
  assert.equal(down.code, 'machine_down', JSON.stringify(down));
  assert.match(down.message, /sigma-1 is not reachable\. Nothing was sent to it\./);
  const refusedWrite = (await here.run('verify-apply', { session: 'work', confirm: 'apply:work' }, 'sigma')).json;
  assert.equal(refusedWrite.code, 'machine_down');
  const kept = (await here.run('snapshot-data', undefined, 'sigma')).json.data;
  assert.equal(kept.machine.stale, true);
  assert.equal(kept.workspaces.length, snap.workspaces.length);
  const after = (await here.run('machines', { fresh: true })).json.data.machines;
  assert.equal(after[1].status, 'down');
  assert.match(after[1].reason, /forward to sigma-1 is not open/);
  assert.equal((await here.run('sessions')).json.status, 'ok');

  // the forward is back but sigma's organizer is stopped: the forward answers, sigma does not, and the reason says which
  await reopen();
  sigma.run('setup/organizer-serve.sh', '--port', String(sigma.organizerPort), 'stop');
  const stopped = (await here.run('machines', { fresh: true })).json.data.machines[1];
  assert.equal(stopped.status, 'down');
  assert.match(stopped.reason, /does not|forward/);
});

// firstmate's own function for the identity of a process, which a watcher's lock records (bin/fm-wake-lib.sh: `ps` on macOS, /proc on Linux).
const wakeLib = [process.env.FM_WAKE_LIB, path.join(os.homedir(), 'workspace', 'firstmate', 'bin', 'fm-wake-lib.sh')].filter(Boolean).find((file) => fs.existsSync(file));

test('a firstmate home on the node can be armed through the forward: its watcher is verified the way firstmate records it on this system', { skip: !tcpAllowed ? 'this machine is shared: the labs here need loopback TCP' : (wakeLib ? false : 'needs firstmate\'s bin/fm-wake-lib.sh (FM_WAKE_LIB) to write the identity the way firstmate does') }, async (t) => {
  let watcher;
  t.after(() => { if (watcher) watcher.kill(); });
  let home;
  const { sigma, here } = await machines(t, async (sigma) => {
    // a firstmate home (state/, data/, config/, registered by its lock), one second-mate record, and a stand-in watcher: `bash <code>/bin/fm-watch.sh`, which keeps its beat fresh
    home = path.join(sigma.base, 'fm-home');
    const code = path.join(sigma.base, 'fm-code');
    const sm = path.join(sigma.base, 'fm-sm-home');
    for (const dir of ['state', 'data', 'config']) fs.mkdirSync(path.join(home, dir), { recursive: true });
    fs.mkdirSync(path.join(code, 'bin'), { recursive: true });
    fs.mkdirSync(sm, { recursive: true });
    fs.writeFileSync(path.join(home, 'state', '.lock-session'), 'lab\n');
    fs.writeFileSync(path.join(sm, '.fm-secondmate-home'), 'sm-a\n');
    fs.writeFileSync(path.join(home, 'state', 'sm-a.meta'), `kind=secondmate\nharness=claude\nhome=${fs.realpathSync(sm)}\n`);
    const watcherPath = path.join(fs.realpathSync(code), 'bin', 'fm-watch.sh');
    fs.writeFileSync(watcherPath, '#!/bin/bash\nwhile :; do touch "$FM_BEAT"; sleep 2; done\n', { mode: 0o755 });
    fs.writeFileSync(path.join(code, 'bin', 'fm-rollover.sh'), ': rollover-live rollover-crew-live rollover-off rollover-primary-live rollover-primary-off\n');
    const beat = path.join(fs.realpathSync(home), 'state', '.last-watcher-beat');
    watcher = spawn('bash', [watcherPath], { env: { PATH: process.env.PATH, FM_BEAT: beat }, stdio: 'ignore' });
    for (let i = 0; i < 50 && !fs.existsSync(beat); i += 1) await new Promise((resolve) => setTimeout(resolve, 100));
    const identity = execFileSync('bash', ['-c', `. "${wakeLib}"; fm_pid_identity ${watcher.pid}`], { encoding: 'utf8' }).trim();
    const owner = path.join(fs.realpathSync(home), 'state', '.watch.lock.owner.LAB123');
    fs.mkdirSync(owner);
    fs.writeFileSync(path.join(owner, 'pid'), `${watcher.pid}\n`);
    fs.writeFileSync(path.join(owner, 'fm-home'), `${fs.realpathSync(home)}\n`);
    fs.writeFileSync(path.join(owner, 'watcher-path'), `${watcherPath}\n`);
    fs.writeFileSync(path.join(owner, 'pid-identity'), `${identity}\n`);
    fs.symlinkSync(owner, path.join(fs.realpathSync(home), 'state', '.watch.lock'));
    sigma.env.HERDR_ORGANIZER_ROLLOVER_HOMES = `lab=${fs.realpathSync(home)}`;
  });

  // sigma says what its switches say, and that its watcher runs: the identity firstmate wrote is the one sigma's organizer reads back from this system
  const state = (await here.run('rollover-state', undefined, 'sigma')).json;
  assert.equal(state.status, 'ok', JSON.stringify(state));
  assert.equal(state.data.platform_supported, true);
  assert.equal(state.data.homes.length, 1);
  const lab = state.data.homes[0];
  assert.equal(lab.watcher, 'running', JSON.stringify(lab));
  // armed from the owner's page: the one file in that home's config, created by sigma's organizer under its own confirm token and lock
  const id = lab.id;
  const armed = (await here.run('rollover-arm', { home: id, kind: 'second-mates', ids: ['sm-a'], confirm: `rollover-arm:${id}:second-mates:sm-a` }, 'sigma')).json;
  assert.equal(armed.status, 'ok', JSON.stringify(armed));
  assert.equal(armed.data.created, true);
  assert.equal(armed.data.file, 'rollover-live');
  assert.deepEqual(fs.readdirSync(path.join(home, 'config')), ['rollover-live']);
  assert.match(fs.readFileSync(path.join(home, 'config', 'rollover-live'), 'utf8'), /^# created by the Herdr organizer page[^\n]*\nsm-a\n$/);
  // the audit line says the request came from the owner's machine through its organizer
  const auditDir = path.join(sigma.root, 'setup', 'herdr', 'state', 'workspace-organizer', 'rollover-switches');
  assert.match(fs.readFileSync(path.join(auditDir, 'audit.log'), 'utf8'), /via mac/);
  // and undone the same way
  const undone = (await here.run('rollover-undo', { home: id, file: 'rollover-live' }, 'sigma')).json;
  assert.equal(undone.status, 'ok', JSON.stringify(undone));
  assert.deepEqual(fs.readdirSync(path.join(home, 'config')), []);
  // a watcher that is not the process its lock names is not trusted, whatever system this is: the lock now names another process
  const owner = path.join(fs.realpathSync(home), 'state', '.watch.lock.owner.LAB123');
  fs.writeFileSync(path.join(owner, 'pid-identity'), 'not the identity of that process\n');
  const refused = (await here.run('rollover-arm', { home: id, kind: 'second-mates', ids: ['sm-a'], confirm: `rollover-arm:${id}:second-mates:sm-a` }, 'sigma')).json;
  assert.equal(refused.status, 'error');
  assert.equal(refused.code, 'no_watcher');
  assert.deepEqual(fs.readdirSync(path.join(home, 'config')), [], 'nothing was written');
});
