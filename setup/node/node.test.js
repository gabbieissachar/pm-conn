'use strict';

// node --test setup/node/node.test.js
// The node of a shared machine, run for real in a lab (lab.js): a stamped copy of setup/ without the reader store, the fake Herdr, a fixture home, and requests over the unix
// socket carrying the Host the owner's SSH forward would give a browser. Real servers, real sockets, real shell scripts; no TCP listener except in the one test about a private
// machine; nothing outside the lab's own folder.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const http = require('http');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');
const { makeLab, SESSION_ID } = require('./lab');
const { readMachine } = require('./machine');

const modeOf = (file) => fs.lstatSync(file).mode & 0o777;
const holders = (file) => spawnSync('lsof', ['-t', '--', file], { encoding: 'utf8' }).stdout.split('\n').filter(Boolean);
const tcpListeners = (pid) => spawnSync('lsof', ['-nP', '-a', '-p', pid, '-iTCP', '-sTCP:LISTEN', '-Fn'], { encoding: 'utf8' }).stdout.split('\n').filter((line) => line.startsWith('n'));
// A shared machine opens no TCP listener, not even for a test: the one test of a private machine's TCP start runs where loopback is the owner's own (test.sh says so).
const tcpAllowed = process.env.CONN_TEST_ALLOW_TCP === '1' || readMachine().tier !== 'shared';
const NAVIGATE = { 'sec-fetch-mode': 'navigate', 'sec-fetch-dest': 'document', 'sec-fetch-site': 'none' };

test('node.sh start serves the reader and the organizer on owner-only sockets with no TCP listener, and a browser behind the owner\'s forward reaches both', async (t) => {
  const lab = await makeLab();
  t.after(() => lab.stop());
  const started = lab.run('setup/node/node.sh', 'start');
  assert.equal(started.status, 0, started.stdout + started.stderr);
  assert.match(started.stdout, /Reader server started on the socket/);
  assert.match(started.stdout, /Organizer server started on the socket/);

  // owner-only: the socket 0600, its folder 0700, held by one process each, which holds no TCP listener at all
  assert.equal(modeOf(lab.nodeDir), 0o700);
  for (const socket of [lab.readerSocket, lab.organizerSocket]) {
    assert.ok(fs.lstatSync(socket).isSocket());
    assert.equal(modeOf(socket), 0o600);
    assert.equal(fs.lstatSync(socket).uid, process.getuid());
    const pids = holders(socket);
    assert.equal(pids.length, 1, socket);
    assert.deepEqual(tcpListeners(pids[0]), [], socket + ' holds a TCP listener');
  }
  assert.equal(fs.existsSync(path.join(lab.root, 'setup', 'transcript-reader', 'store')), false, 'the node holds no reader store code');

  // the reader as the forward delivers it: its page carries the token, its API answers with it, and the Host must be the forward's own address
  const { page, token } = await lab.readerToken(lab.readerPort);
  assert.equal(page.status, 200);
  assert.ok(token, 'the page carries the per-start token');
  assert.match(page.raw, /LAB PAGE/);
  const authed = { 'x-transcript-reader-token': token, 'sec-fetch-site': 'same-origin' };
  const state = await lab.request({ port: lab.readerPort, path: '/api/transcript-reader/state', headers: authed });
  assert.equal(state.status, 200, state.raw);
  assert.equal(state.json().status, 'ok');
  assert.equal((await lab.request({ port: lab.readerPort, path: '/api/transcript-reader/state', headers: { ...authed, host: 'localhost:8768' } })).status, 403, 'another port in the Host is refused');
  assert.equal((await lab.request({ port: lab.readerPort, path: '/api/transcript-reader/state', headers: { ...authed, host: 'example.com' } })).status, 403, 'a name that is not loopback is refused');
  assert.equal((await lab.request({ port: lab.readerPort, path: '/api/transcript-reader/state' })).status, 403, 'no token, no answer');
  const offline = await lab.request({ port: lab.readerPort, path: '/api/transcript-reader/copy-sync?copy=hosted', headers: authed });
  assert.equal(offline.status, 403, 'no offline copy is built on a shared machine');
  assert.equal(offline.json().code, 'not_on_this_machine');

  // the organizer as the forward delivers it: its page, its token and a read of the machine's Herdr sessions
  const origin = `http://localhost:${lab.organizerPort}`;
  const organizerPage = await lab.request({ port: lab.organizerPort, path: '/apps/wip-herdr-workspace-organizer.html', headers: NAVIGATE });
  assert.equal(organizerPage.status, 200);
  assert.match(organizerPage.raw, /Workspace organizer/);
  const handed = await lab.request({ port: lab.organizerPort, path: '/api/herdr-organizer/token', headers: { 'sec-fetch-site': 'same-origin' } });
  assert.equal(handed.status, 200);
  const sessions = await lab.request({ port: lab.organizerPort, path: '/api/herdr-organizer/run', method: 'POST', headers: { origin, 'sec-fetch-site': 'same-origin', [handed.json().header]: handed.json().token }, body: { action: 'sessions', params: {} } });
  assert.equal(sessions.status, 200, sessions.raw);
  assert.deepEqual(JSON.stringify(sessions.json()).includes('"work"'), true, 'the organizer lists the machine\'s own Herdr session');
  assert.equal((await lab.request({ port: lab.organizerPort, path: '/api/herdr-organizer/token', headers: { host: 'localhost:8767', 'sec-fetch-site': 'same-origin' } })).status, 403);

  // status says so, and a second start leaves the running servers alone
  const status = lab.run('setup/node/node.sh', 'status');
  assert.equal(status.status, 0, status.stdout);
  assert.equal((status.stdout.match(/No TCP listener, no tailnet address\./g) || []).length, 2);
  assert.match(status.stdout, /The copy matches its stamp/);
  assert.match(lab.run('setup/node/node.sh', 'start').stdout, /already running on the socket/);

  // the herdr stand-in was only asked to read: no prompt, and no session started
  const asked = fs.readFileSync(lab.env.FAKE_HERDR_LOG, 'utf8');
  assert.equal(/PROMPT/.test(asked), false);
  assert.equal(/session (start|stop|delete|create)/.test(asked), false);

  const stopped = lab.run('setup/node/node.sh', 'stop');
  assert.equal(stopped.status, 0, stopped.stdout);
  assert.equal(fs.existsSync(lab.readerSocket) || fs.existsSync(lab.organizerSocket), false, 'stopping removes both sockets');
  assert.equal(lab.run('setup/node/node.sh', 'status').status, 1);
});

test('a node holds no key file for Conn and serves no route for Conn, even when the environment asks for it', async (t) => {
  const lab = await makeLab();
  t.after(() => lab.stop());
  const keyFile = path.join(lab.home, 'conn-route-asked-for.json');
  const defaultKeyFile = path.join(lab.home, '.config', 'conn-transcript-reader', 'conn-route.json');
  // serve.sh is told, in its one line, that the route was asked for and left off
  const started = spawnSync('bash', [path.join(lab.root, 'setup/node/node.sh'), 'start'], { env: { ...lab.env, CONN_READER_CONN_ROUTE: '1', CONN_READER_CONN_FILE: keyFile }, encoding: 'utf8', timeout: 120000 });
  assert.equal(started.status, 0, started.stdout + started.stderr);
  assert.match(started.stdout, /Left off on a socket node .*: CONN_ROUTE\./);
  // nothing was published, at the file the environment named or at the owner's default
  for (const file of [keyFile, defaultKeyFile]) assert.equal(fs.existsSync(file), false, file + ' must not exist on a node');
  assert.deepEqual(fs.existsSync(path.dirname(defaultKeyFile)) ? fs.readdirSync(path.dirname(defaultKeyFile)) : [], [], 'no file of the reader\'s own config folder either');
  // and the route is not served: a request to it meets the page guard, never the route's own check of a key
  const conn = await lab.request({ port: lab.readerPort, path: '/api/transcript-reader/conn/ping', headers: { 'x-transcript-reader-conn': 'x'.repeat(64) } });
  assert.equal(conn.status, 403);
  assert.doesNotMatch(conn.raw, /Missing or invalid key|Not served here|Host not allowed for this route/, 'the route for Conn answered: ' + conn.raw);
  assert.equal(lab.run('setup/node/node.sh', 'stop').status, 0);
  for (const file of [keyFile, defaultKeyFile]) assert.equal(fs.existsSync(file), false, file + ' must not exist after a stop either');
});

test('the lab of a shared machine picks its two port numbers without binding a TCP port', async (t) => {
  const net = require('net');
  const real = net.Server.prototype.listen;
  const binds = [];
  net.Server.prototype.listen = function listen(...args) { if (typeof args[0] === 'number' || (args[0] && typeof args[0] === 'object' && 'port' in args[0])) binds.push(args[0]); return real.apply(this, args); };
  let lab;
  try { lab = await makeLab(); } finally { net.Server.prototype.listen = real; }
  t.after(() => lab.stop());
  assert.deepEqual(binds, [], 'the lab asked the system to bind a TCP port');
  assert.ok(Number.isInteger(lab.readerPort) && Number.isInteger(lab.organizerPort) && lab.readerPort !== lab.organizerPort);
  for (const port of [lab.readerPort, lab.organizerPort]) assert.ok(port >= 20000 && port <= 65535 && ![8443, 8767, 8768, 18767, 18768, 4387].includes(port), String(port));
});

test('lab.stop stops the node and removes the lab\'s folder, so a run leaves no copy of setup/ in /tmp', async () => {
  const lab = await makeLab();
  assert.ok(fs.existsSync(path.join(lab.root, 'setup', 'node', 'node.sh')), 'the lab holds a copy');
  await lab.stop();
  assert.equal(fs.existsSync(lab.base), false);
});

const testingDoc = path.join(path.resolve(__dirname, '..', '..'), '.claude', 'references', 'testing.md');
const listTestSh = (script, ...args) => spawnSync('bash', [script, ...args, '--list'], { encoding: 'utf8', env: { ...process.env, CONN_MACHINE_FILE: path.join(__dirname, 'test-machine.json') } });
const listedFiles = (out, label) => ((new RegExp(`^${label}: (.*)$`, 'm').exec(out) || [])[1] || '').split(' ').filter(Boolean);

test('test.sh leaves out every suite testing.md says never to run, and has no flag that puts them back', { skip: !fs.existsSync(testingDoc) && 'testing.md is not in this copy' }, () => {
  const doc = fs.readFileSync(testingDoc, 'utf8');
  const section = doc.slice(doc.indexOf('## Never run'), doc.indexOf('## Traps'));
  // Each line of the section names its folder and then its files, so a name is read as that one file: another of the same name elsewhere does not stand in for it.
  const named = section.split('\n').filter((line) => line.startsWith('- ')).flatMap((line) => {
    const folder = (/`(setup\/[A-Za-z0-9_./-]*\/)`/.exec(line) || [])[1];
    const names = [...line.matchAll(/`([A-Za-z0-9_./-]+\.(?:test\.js|py))`/g)].map((match) => match[1]);
    assert.ok(folder || !names.length, 'a line of the never-run list names files without their folder: ' + line);
    return names.map((name) => folder + name);
  });
  assert.ok(named.length >= 12, 'testing.md names its never-run suites: ' + named.join(' '));
  assert.ok(named.includes('setup/transcript-reader/storeapi/tailnet.test.js'), 'a name written with a folder of its own is read: ' + named.join(' '));
  for (const group of ['node', 'all']) {
    const done = listTestSh(path.join(__dirname, 'test.sh'), group);
    assert.equal(done.status, 0, done.stderr);
    const left = listedFiles(done.stdout, 'left out \\(never run\\)');
    for (const file of named) assert.ok(left.includes(file), `${group}: ${file} is on testing.md's never-run list but test.sh would run it`);
    const runs = ['node', 'reader and organizer', 'python'].flatMap((label) => listedFiles(done.stdout, label));
    for (const file of named) assert.equal(runs.includes(file), false, `${group}: ${file} is listed to run`);
    // the organizer's two suites that write a passcode file and a sign-in file with token fields, and the reader's sync suite with its token-shaped fixtures and stand-in keychain, by path
    for (const file of ['setup/herdr-organizer/test/phone.test.js', 'setup/herdr-organizer/test/api.test.js', 'setup/transcript-reader/test_sync.py']) {
      assert.ok(left.includes(file), `${group}: ${file} writes a credential-shaped file and must be left out`);
      assert.equal(runs.includes(file), false, `${group}: ${file} is listed to run`);
    }
  }
  // the other tests of the same folders stay in: only the listed files are left out
  const all = listTestSh(path.join(__dirname, 'test.sh'), 'all').stdout;
  assert.ok(listedFiles(all, 'reader and organizer').includes('setup/transcript-reader/connroute.test.js'));
  assert.ok(listedFiles(all, 'reader and organizer').includes('setup/herdr-organizer/test/rollover.test.js'));
  // no flag brings the left-out suites back: the owner reads one and runs it by name
  const flagged = listTestSh(path.join(__dirname, 'test.sh'), 'node', '--include-never-run');
  assert.equal(flagged.status, 2);
  assert.match(flagged.stderr, /Unknown option: --include-never-run/);
});

test('every file test.sh runs exists, and a suite added to a test folder later is not run until test.sh names it', (t) => {
  const { REPO } = require('./lab');
  const done = listTestSh(path.join(__dirname, 'test.sh'), 'all');
  assert.equal(done.status, 0, done.stderr);
  const runs = ['node', 'reader and organizer', 'python'].flatMap((label) => listedFiles(done.stdout, label));
  assert.ok(runs.length > 50, runs.join(' '));
  for (const file of runs) assert.ok(fs.existsSync(path.join(REPO, file)), `${file} is named by test.sh and is not there`);
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'cn-testsh-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const later = ['setup/node/zz-later.test.js', 'setup/transcript-reader/zz-later.test.js', 'setup/transcript-reader/test_zz_later.py', 'setup/herdr-organizer/test/zz-later.test.js', 'setup/herdr-organizer/test/test_zz_later.py', 'setup/herdr/test-zz-later.py'];
  for (const file of ['setup/node/test.sh', ...later]) { fs.mkdirSync(path.dirname(path.join(root, file)), { recursive: true }); fs.copyFileSync(file === 'setup/node/test.sh' ? path.join(__dirname, 'test.sh') : __filename, path.join(root, file)); }
  const scratch = listTestSh(path.join(root, 'setup/node/test.sh'), 'all');
  assert.equal(scratch.status, 0, scratch.stderr);
  assert.doesNotMatch(scratch.stdout, /zz[-_]later/, 'a file that test.sh does not name was listed to run');
  assert.deepEqual(['node', 'reader and organizer', 'python'].flatMap((label) => listedFiles(scratch.stdout, label)), runs, 'the lists do not depend on what the folders hold');
});

test('a node\'s copy of setup/ holds every file test.sh names, so the node\'s own run of test.sh meets no missing suite', (t) => {
  const { copyTree, tmp } = require('./lab');
  const base = tmp();
  t.after(() => fs.rmSync(base, { recursive: true, force: true }));
  const root = copyTree(base);
  const done = listTestSh(path.join(root, 'setup', 'node', 'test.sh'), 'all');
  assert.equal(done.status, 0, done.stderr);
  const runs = ['node', 'reader and organizer', 'python'].flatMap((label) => listedFiles(done.stdout, label));
  assert.ok(runs.length > 50, runs.join(' '));
  const absent = runs.filter((file) => !fs.existsSync(path.join(root, file)));
  assert.deepEqual(absent, [], 'test.sh names files that a node\'s copy does not hold (node --test ignores a missing path without a word)');
});

test('in a node\'s copy the Herdr tool\'s test of the real reader store skips itself, since a node holds no store to start', { skip: spawnSync('python3', ['--version']).status !== 0 && 'python3 is not installed' }, (t) => {
  const { copyTree, tmp } = require('./lab');
  const base = tmp();
  t.after(() => fs.rmSync(base, { recursive: true, force: true }));
  const root = copyTree(base);
  assert.equal(fs.existsSync(path.join(root, 'setup', 'transcript-reader', 'store')), false, 'the copy holds no reader store');
  const env = { PATH: process.env.PATH, HOME: path.join(base, 'home'), PYTHONDONTWRITEBYTECODE: '1', CONN_MACHINE_FILE: path.join(root, 'setup', 'node', 'test-machine.json') };
  fs.mkdirSync(env.HOME);
  const done = spawnSync('python3', ['test-workspace-organizer.py', '-v', 'RealServeScriptTests.test_the_real_store_service_is_started_found_and_left_alone'], { cwd: path.join(root, 'setup', 'herdr'), env, encoding: 'utf8', timeout: 120000 });
  assert.equal(done.status, 0, done.stdout + done.stderr);
  assert.match(done.stderr, /Ran 1 test/);
  assert.match(done.stderr, /OK \(skipped=1\)/);
});

test('in a node\'s copy the Herdr tool\'s snapshot reads the node\'s stand-in Herdr in two calls (the session list, then the snapshot), as the organizer\'s snapshot-route test counts them', { skip: spawnSync('python3', ['--version']).status !== 0 && 'python3 is not installed' }, (t) => {
  const { copyTree, tmp } = require('./lab');
  const base = tmp();
  t.after(() => fs.rmSync(base, { recursive: true, force: true }));
  const root = copyTree(base);
  assert.equal(fs.existsSync(path.join(root, 'setup', 'transcript-reader', 'e2e')), false, 'the copy holds no browser gates');
  const calls = path.join(base, 'calls.log');
  fs.writeFileSync(calls, '');
  fs.mkdirSync(path.join(base, 'bin'));
  fs.mkdirSync(path.join(base, 'home'));
  const shim = path.join(base, 'bin', 'herdr');
  fs.writeFileSync(shim, ['#!/bin/sh', `echo "$*" >> '${calls}'`, `exec '${process.execPath}' '${path.join(root, 'setup', 'node', 'fake-herdr.js')}' "$@"`, ''].join('\n'));
  fs.chmodSync(shim, 0o755);
  const env = { PATH: path.join(base, 'bin') + path.delimiter + process.env.PATH, HOME: path.join(base, 'home'), PYTHONDONTWRITEBYTECODE: '1', CONN_MACHINE_FILE: path.join(root, 'setup', 'node', 'test-machine.json') };
  const done = spawnSync('python3', [path.join(root, 'setup', 'herdr', 'workspace-organizer.py'), 'snapshot'], { cwd: root, env, encoding: 'utf8', timeout: 60000 });
  assert.equal(done.status, 0, done.stdout + done.stderr);
  assert.deepEqual(fs.readFileSync(calls, 'utf8').split('\n').filter(Boolean), ['session list --json', '--session work api snapshot']);
  assert.ok(fs.existsSync(path.join(root, 'setup', 'herdr', 'state', 'workspace-organizer', 'live-snapshot.json')), 'the snapshot file is written beside the tool, inside the copy');
});

test('a copy that differs from its stamp, or has none, starts nothing', async (t) => {
  const lab = await makeLab();
  t.after(() => lab.stop());
  const api = path.join(lab.root, 'setup', 'transcript-reader', 'api.js');
  const original = fs.readFileSync(api);
  fs.appendFileSync(api, '\n// a hand edit\n');
  const refused = lab.run('setup/node/node.sh', 'start');
  assert.equal(refused.status, 1);
  assert.match(refused.stdout, /differs from its stamp: 1 changed/);
  assert.match(refused.stdout, /setup\/transcript-reader\/api\.js/);
  assert.match(refused.stderr, /Not starting/);
  assert.equal(fs.existsSync(lab.nodeDir), false, 'nothing was created');
  fs.writeFileSync(api, original);
  const stamped = path.join(lab.root, 'setup', '.conn-node-stamp.json');
  const text = fs.readFileSync(stamped);
  fs.writeFileSync(stamped, '{}');
  assert.equal(lab.run('setup/node/node.sh', 'start').status, 1);
  fs.writeFileSync(stamped, text);
  assert.equal(lab.run('setup/node/node.sh', 'verify').status, 0);
});

test('on a shared machine the serve scripts serve on a socket even without --socket, and refuse the tailnet, a passcode and a certificate', async (t) => {
  const lab = await makeLab();
  t.after(() => lab.stop());
  const serve = (...args) => lab.run('setup/transcript-reader/serve.sh', ...args);
  const organizer = (...args) => lab.run('setup/organizer-serve.sh', ...args);
  for (const args of [['start', '--tailnet'], ['start', '--tailnet-https'], ['restart', '--tailnet']]) {
    const refused = serve(...args);
    assert.equal(refused.status, 2, args.join(' '));
    assert.match(refused.stdout, /serves no tailnet address/);
  }
  assert.equal(spawnSync('bash', [path.join(lab.root, 'setup/transcript-reader/serve.sh'), 'start'], { env: { ...lab.env, CONN_READER_TAILNET: '1' }, encoding: 'utf8' }).status, 2, 'the environment cannot ask for it either');
  for (const word of ['passcode', 'cert']) {
    const refused = serve(word);
    assert.equal(refused.status, 2, word);
    assert.match(refused.stdout, /no phone address/);
  }
  const noTailnet = organizer('--tailnet');
  assert.equal(noTailnet.status, 2);
  assert.match(noTailnet.stderr, /serves no tailnet address/);

  // a plain `start` on a shared machine is a socket start, on the node's own folder and ports; the switches that need the store stay off however they are asked for
  const start = spawnSync('bash', [path.join(lab.root, 'setup/transcript-reader/serve.sh'), 'start'], { env: { ...lab.env, CONN_READER_BOARD: '1', CONN_READER_BOARD_SEND: '1', CONN_READER_PERMISSIONS: '1', CONN_READER_STORE_RECORDER: process.execPath, CONN_READER_STORE_API: '1' }, encoding: 'utf8' });
  assert.equal(start.status, 0, start.stdout);
  assert.match(start.stdout, /Reader server started on the socket .*reader\.sock \(http:\/\/localhost:18768 in the browser's address\)/);
  assert.match(start.stdout, /Left off on a socket node .*: BOARD BOARD_SEND PERMISSIONS STORE_RECORDER\./);
  const status = serve('status');
  assert.match(status.stdout, /Switches on in the running reader: none\./);
  assert.match(status.stdout, /No TCP listener, no tailnet address\./);
  const [pid] = holders(lab.readerSocket);
  assert.deepEqual(tcpListeners(pid), []);
  assert.equal(modeOf(lab.readerSocket), 0o600);
  assert.match(serve('stop').stdout, /Stopped the reader server on the socket/);
  assert.equal(fs.existsSync(lab.readerSocket), false);

  const org = organizer();
  assert.equal(org.status, 0, org.stderr);
  assert.match(org.stdout, /Organizer server started on the socket .*organizer\.sock \(http:\/\/localhost:18767 in the browser's address\)/);
  assert.match(fs.readFileSync(path.join(lab.nodeDir, 'organizer-18767.log'), 'utf8'), /Organizer serving on socket/, 'the log is in the owner-only folder, not /tmp');
  assert.equal(modeOf(path.join(lab.nodeDir, 'organizer-18767.log')), 0o600);
  assert.match(organizer('stop').stdout, /Stopped the organizer server on the socket/);
  assert.match(organizer('stop').stdout, /Nothing serves the socket/);
});

test('a server started by hand on a socket leaves off what needs the store or the phone, whatever the environment asks for', async (t) => {
  const { spawn } = require('child_process');
  const lab = await makeLab();
  t.after(() => lab.stop());
  const server = path.join(lab.root, 'setup', 'transcript-reader', 'server.js');
  const child = spawn(process.execPath, [server, '--port', String(lab.readerPort), '--root', lab.root, '--socket', lab.readerSocket],
    { env: { ...lab.env, CONN_READER_BOARD: '1', CONN_READER_BOARD_SEND: '1', CONN_READER_PERMISSIONS: '1', CONN_READER_STORE_RECORDER: process.execPath }, stdio: ['ignore', 'pipe', 'pipe'] });
  t.after(() => { child.kill('SIGTERM'); });
  const ready = await new Promise((resolve) => {
    let out = '';
    const timer = setTimeout(() => resolve(false), 20000);
    child.stdout.on('data', (chunk) => { out += chunk; if (/serving .* on socket/.test(out)) { clearTimeout(timer); resolve(true); } });
    child.on('exit', () => { clearTimeout(timer); resolve(false); });
  });
  assert.ok(ready, 'the server did not start on its socket');
  const { token } = await lab.readerToken(lab.readerPort);
  assert.ok(token);
  const authed = { 'x-transcript-reader-token': token, 'sec-fetch-site': 'same-origin' };
  const permissions = await lab.request({ port: lab.readerPort, path: '/api/transcript-reader/permissions', headers: authed });
  assert.equal(permissions.status, 404, 'permission asks are off on a socket: ' + permissions.raw);
  const state = await lab.request({ port: lab.readerPort, path: '/api/transcript-reader/state', headers: authed });
  assert.equal(state.status, 200, state.raw);
  assert.equal('board' in state.json(), false, 'the Tasks board is off on a socket');
});

test('start() on a socket serves no route for Conn and writes no key file, even when its caller asks for it', async (t) => {
  const lab = await makeLab();
  t.after(() => lab.stop());
  const { start } = require(path.join(lab.root, 'setup', 'transcript-reader', 'server.js'));
  const keyFile = path.join(lab.home, 'conn-route-asked-for.json');
  const home = process.env.HOME;
  process.env.HOME = lab.home;   // os.homedir() is the lab's, so nothing of the reader's own is read or written outside it
  let server;
  try {
    server = await start({ root: lab.root, port: lab.readerPort, socket: lab.readerSocket, connRoute: { file: keyFile }, worker: false, watch: false, offlineCopies: false });
  } finally { process.env.HOME = home; }
  t.after(() => server.close());
  assert.equal(fs.existsSync(keyFile), false, 'a socket server wrote a Conn key file');
  const conn = await lab.request({ port: lab.readerPort, path: '/api/transcript-reader/conn/ping', headers: { 'x-transcript-reader-conn': 'x'.repeat(64) } });
  assert.doesNotMatch(conn.raw, /Missing or invalid key|Not served here|Host not allowed for this route/, 'the route for Conn answered: ' + conn.raw);
});

test('an empty --port is refused by both serve scripts, as it always was (only a missing one takes the default)', async (t) => {
  const lab = await makeLab();
  t.after(() => lab.stop());
  for (const script of ['setup/transcript-reader/serve.sh', 'setup/organizer-serve.sh']) {
    const refused = lab.run(script, ...(script.endsWith('organizer-serve.sh') ? [] : ['start']), '--port', '');   // the organizer's script starts with no command word
    assert.equal(refused.status, 2, script + ': ' + refused.stdout + refused.stderr);
    assert.match(refused.stdout + refused.stderr, /Invalid port/);
    assert.equal(fs.existsSync(lab.readerSocket) || fs.existsSync(lab.organizerSocket), false, 'nothing was started');
  }
});

test('an option that takes a value, given none, is refused with a sentence and exit 2 by every script that has one: it never loops or exits unexplained', async (t) => {
  const lab = await makeLab();
  t.after(() => lab.stop());
  const cases = [
    ['setup/node/test.sh', ['--list', '--concurrency']],
    ['setup/transcript-reader/serve.sh', ['status', '--port']],
    ['setup/transcript-reader/serve.sh', ['status', '--socket']],
    ['setup/transcript-reader/serve.sh', ['status', '--https-port']],
    ['setup/organizer-serve.sh', ['status', '--port']],
    ['setup/organizer-serve.sh', ['status', '--socket']],
    ['setup/node/deploy.sh', ['plan', '--host']],
    ['setup/node/deploy.sh', ['plan', '--commit']],
    ['setup/node/deploy.sh', ['plan', '--dest']],
    ['setup/node/forward.sh', ['command', '--host']],
    ['setup/node/forward.sh', ['command', '--dest']],
  ];
  for (const [script, args] of cases) {
    const done = spawnSync('bash', [path.join(lab.root, script), ...args], { env: lab.env, encoding: 'utf8', timeout: 20000 });
    const label = `${script} ${args.join(' ')}: status ${done.status}, signal ${done.signal}: ${done.stdout}${done.stderr}`;
    assert.equal(done.status, 2, label);
    assert.ok((done.stdout + done.stderr).includes(`${args[args.length - 1]} needs a value.`), label);
  }
  assert.equal(fs.existsSync(lab.readerSocket) || fs.existsSync(lab.organizerSocket), false, 'nothing was started');
});

test('a server started by hand on a shared machine without --socket refuses, and so does the store API on a socket', async (t) => {
  const lab = await makeLab();
  t.after(() => lab.stop());
  const server = path.join(lab.root, 'setup', 'transcript-reader', 'server.js');
  const bare = spawnSync(process.execPath, [server, '--port', String(lab.readerPort), '--root', lab.root], { env: lab.env, encoding: 'utf8' });
  assert.equal(bare.status, 2);
  assert.match(bare.stderr, /This machine is shared .* serves on a socket only/);
  const onSocket = spawnSync(process.execPath, [server, '--port', String(lab.readerPort), '--root', lab.root, '--socket', lab.readerSocket], { env: { ...lab.env, CONN_READER_STORE_API: '1' }, encoding: 'utf8' });
  assert.equal(onSocket.status, 2);
  assert.match(onSocket.stderr, /no reader store runs there/);
  const tailnet = spawnSync(process.execPath, [server, '--port', String(lab.readerPort), '--root', lab.root, '--socket', lab.readerSocket, '--tailnet-ip', '100.64.0.1'], { env: lab.env, encoding: 'utf8' });
  assert.equal(tailnet.status, 2);
  assert.match(tailnet.stderr, /serves no tailnet address/);
  assert.equal(fs.existsSync(lab.readerSocket), false);
});

test('a private machine is untouched: the same scripts bind loopback TCP as they always did', { skip: !tcpAllowed && 'this machine is shared, and a shared machine opens no TCP listener, not even for a test' }, async (t) => {
  const lab = await makeLab({ tier: 'private' });
  t.after(() => { lab.run('setup/transcript-reader/serve.sh', 'stop', '--port', String(lab.readerPort)); lab.run('setup/organizer-serve.sh', 'stop', '--port', String(lab.organizerPort)); return lab.stop(); });
  const start = lab.run('setup/transcript-reader/serve.sh', 'start', '--port', String(lab.readerPort));
  assert.equal(start.status, 0, start.stdout);
  assert.match(start.stdout, new RegExp(`Reader server started: http://localhost:${lab.readerPort}`));
  assert.match(lab.run('setup/transcript-reader/serve.sh', 'status', '--port', String(lab.readerPort)).stdout, /Tailnet address not served \(loopback only\)/);
  const org = lab.run('setup/organizer-serve.sh', '--port', String(lab.organizerPort));
  assert.equal(org.status, 0, org.stderr);
  assert.match(org.stdout, new RegExp(`Organizer server started at http://localhost:${lab.organizerPort}`));
  assert.equal(fs.existsSync(lab.readerSocket), false);
  assert.match(lab.run('setup/organizer-serve.sh', 'stop', '--port', String(lab.organizerPort)).stdout, /Stopped the organizer server on port/);
  assert.match(lab.run('setup/transcript-reader/serve.sh', 'stop', '--port', String(lab.readerPort)).stdout, /Stopped the reader server on port/);
});

test('node.sh paths names the sockets and the ports a browser\'s address carries; init writes the machine file once', async (t) => {
  const lab = await makeLab();
  t.after(() => lab.stop());
  const paths = lab.run('setup/node/node.sh', 'paths').stdout;
  assert.match(paths, new RegExp(`reader_socket=${lab.readerSocket}\\n`));
  assert.match(paths, new RegExp(`reader_port=${lab.readerPort}\\n`));
  assert.match(paths, new RegExp(`organizer_socket=${lab.organizerSocket}\\n`));
  assert.match(paths, new RegExp(`home=${lab.home}\\n`));
  const target = path.join(lab.base, 'fresh', 'machine.json');
  const env = { ...lab.env, CONN_MACHINE_FILE: target };
  const init = (...args) => spawnSync('bash', [path.join(lab.root, 'setup/node/node.sh'), 'init', ...args], { env, encoding: 'utf8' });
  const first = init('--id', 'sigma', '--label', 'node one', '--alias', '/Users/someone');
  assert.equal(first.status, 0, first.stderr);
  assert.match(first.stdout, /machine sigma, shared, home spellings \/Users\/someone/);
  assert.equal(modeOf(target), 0o600);
  assert.deepEqual(JSON.parse(fs.readFileSync(target, 'utf8')), { id: 'sigma', label: 'node one', tier: 'shared', home_aliases: ['/Users/someone'] });
  assert.match(init('--id', 'other').stderr, /exists\. Pass --force/);
  assert.equal(init('--id', 'other', '--force').status, 0);
  assert.match(init('--id', 'Bad Id').stderr, /"id"/);
  assert.match(init('--label', 'x').stderr, /needs --id/);
  assert.match(init('--id', 'x', '--alias', '/Users').stderr, /too short/);
  assert.equal(JSON.parse(fs.readFileSync(target, 'utf8')).id, 'other', 'a refused init changes nothing');
  void SESSION_ID;
});

test('node.sh build makes the reader\'s pages once from its list, and start says so when there is no page yet', async (t) => {
  const lab = await makeLab({ page: false });
  t.after(() => lab.stop());
  const page = path.join(lab.root, 'setup', 'transcript-reader', 'out', 'live', 'index.html');
  const started = lab.run('setup/node/node.sh', 'start');
  assert.equal(started.status, 0, started.stdout + started.stderr);
  assert.match(started.stdout, /The reader has no page yet\. Build it once: bash setup\/node\/node\.sh build/);
  assert.equal((await lab.request({ port: lab.readerPort, path: '/setup/transcript-reader/out/live/index.html', headers: NAVIGATE })).status, 404);
  const built = lab.run('setup/node/node.sh', 'build');
  assert.equal(built.status, 0, built.stdout + built.stderr);
  assert.ok(fs.existsSync(page), 'the lite page is written');
  assert.equal(fs.existsSync(path.join(lab.root, 'setup', 'transcript-reader', 'out', 'prototype.html')) && fs.statSync(path.join(lab.root, 'setup', 'transcript-reader', 'out', 'prototype.html')).size > 100000, false, 'no embedded page is written on a node');
  const { page: served, token } = await lab.readerToken(lab.readerPort);
  assert.equal(served.status, 200);
  assert.ok(token);
  const saysNode = (answer) => (/<meta name="reader-node" content="([^"]*)">/.exec(answer.raw) || [])[1];
  assert.equal(saysNode(served), '1', 'the page of a shared machine\'s node says so, and converts a HEIC itself');
  assert.equal(lab.run('setup/node/node.sh', 'verify').status, 0, 'a build writes only under out/, which the stamp leaves out');

  // the same build served on a socket by a private machine says nothing
  assert.equal(lab.run('setup/node/node.sh', 'stop').status, 0);
  fs.writeFileSync(lab.machineFile, JSON.stringify({ id: 'labm', label: 'lab mac', tier: 'private' }));
  const server = path.join(lab.root, 'setup', 'transcript-reader', 'server.js');
  const child = require('child_process').spawn(process.execPath, [server, '--port', String(lab.readerPort), '--root', lab.root, '--socket', lab.readerSocket], { env: lab.env, stdio: ['ignore', 'pipe', 'ignore'] });
  t.after(() => { child.kill('SIGTERM'); });
  const ready = await new Promise((resolve) => {
    let out = '';
    const timer = setTimeout(() => resolve(false), 20000);
    child.stdout.on('data', (chunk) => { out += chunk; if (/serving .* on socket/.test(out)) { clearTimeout(timer); resolve(true); } });
    child.on('exit', () => { clearTimeout(timer); resolve(false); });
  });
  assert.ok(ready, 'the server did not start on its socket');
  assert.equal(saysNode((await lab.readerToken(lab.readerPort)).page), '');
});

// What a linked machine reads from a node: the peer lane, asked as the link asks it (hello for the token, then the list).
function peerGet(lab, target, headers = {}) {
  return new Promise((resolve, reject) => {
    const req = http.request({ socketPath: lab.peerSocket, path: target, headers: { host: 'peer', ...headers } }, (res) => {
      let raw = '';
      // As text: a Buffer chunk that ends inside a multi-byte character would otherwise be joined as a replacement character.
      res.setEncoding('utf8');
      res.on('data', (chunk) => { raw += chunk; });
      res.on('end', () => resolve(JSON.parse(raw)));
    });
    req.on('error', reject);
    req.end();
  });
}
async function linked(lab) {
  const { token } = await peerGet(lab, '/peer/v1/hello');
  return async () => (await peerGet(lab, '/peer/v1/sessions', { 'x-peer-token': token })).sessions;
}
// The list, asked every 300 ms until `done` accepts it or the time is up; the last one read.
async function listedWithin(list, ms, done = (sessions) => sessions.length > 0) {
  const end = Date.now() + ms;
  for (;;) {
    const sessions = await list();
    if (done(sessions) || Date.now() > end) return sessions;
    await new Promise((resolve) => setTimeout(resolve, 300));
  }
}
const logOf = (lab) => path.join(lab.home, '.claude', 'projects', '-lab-alpha', lab.sessionId + '.jsonl');
const outOf = (lab, name) => path.join(lab.root, 'setup', 'transcript-reader', 'out', name);

test('a linked machine sees the node\'s live sessions with no click on the node: the live pane\'s session is listed while the peer lane is read', async (t) => {
  const lab = await makeLab({ page: false });
  t.after(() => lab.stop());
  const started = lab.run('setup/node/node.sh', 'start');
  assert.equal(started.status, 0, started.stdout + started.stderr);
  const sessions = await listedWithin(await linked(lab), 20000);
  assert.deepEqual(sessions.map((s) => [s.id, s.pane && s.pane.live]), [[SESSION_ID, true]]);
  assert.equal(fs.readFileSync(outOf(lab, 'sessions.txt'), 'utf8'), SESSION_ID + '\n');
});

test('a session that starts after the link is up is listed too, once it has a log', async (t) => {
  const lab = await makeLab({ page: false });
  t.after(() => lab.stop());
  const log = fs.readFileSync(logOf(lab), 'utf8');
  fs.rmSync(logOf(lab));  // the pane runs a session that has written nothing yet
  const started = lab.run('setup/node/node.sh', 'start');
  assert.equal(started.status, 0, started.stdout + started.stderr);
  const list = await linked(lab);
  assert.deepEqual(await listedWithin(list, 2000), []);
  fs.writeFileSync(logOf(lab), log);
  assert.deepEqual((await listedWithin(list, 20000)).map((s) => s.id), [SESSION_ID]);
});

test('a session a person closed on the node stays off the list a linked machine reads', async (t) => {
  const lab = await makeLab({ page: false });
  t.after(() => lab.stop());
  fs.mkdirSync(outOf(lab, ''), { recursive: true, mode: 0o700 });
  fs.writeFileSync(outOf(lab, 'closed.txt'), SESSION_ID + '\n');
  const started = lab.run('setup/node/node.sh', 'start');
  assert.equal(started.status, 0, started.stdout + started.stderr);
  assert.deepEqual(await listedWithin(await linked(lab), 4000), []);
  assert.equal(fs.existsSync(outOf(lab, 'sessions.txt')), false);
});

// ---- the phone switch (slice S6). The lab's stand-in tailscale keeps every one of these off the network: it knows no address, or one that with no passcode is never bound.

const PHONE_OWNER = 'owner@example.invalid';
const PHONE_IP = '100.101.102.103';

test('a message sent through the node\'s socket reaches the pane, as the owner\'s forward sends it', async (t) => {
  const lab = await makeLab();
  t.after(() => lab.stop());
  assert.equal(lab.run('setup/node/node.sh', 'start').status, 0);
  fs.mkdirSync(path.join(lab.root, 'setup', 'transcript-reader', 'out'), { recursive: true });
  fs.writeFileSync(path.join(lab.root, 'setup', 'transcript-reader', 'out', 'sessions.txt'), lab.sessionId + '\n');
  const { token } = await lab.readerToken(lab.readerPort);
  // a slash command: the server does not wait ten seconds for the fake agent's log to take it
  const sent = await lab.request({ port: lab.readerPort, path: '/api/transcript-reader/send', method: 'POST', headers: { 'x-transcript-reader-token': token, origin: `http://localhost:${lab.readerPort}`, 'sec-fetch-site': 'same-origin' }, body: { session_id: lab.sessionId, text: '/status' } });
  assert.equal(sent.status, 200, sent.raw);
  assert.match(fs.readFileSync(lab.env.FAKE_HERDR_LOG, 'utf8'), /agent prompt w1:p1 \/status/);
});

test('with the phone switched on the start scripts take it, and serve no address while Tailscale gives none', async (t) => {
  const lab = await makeLab();
  t.after(() => lab.stop());
  const node = (...args) => lab.run('setup/node/node.sh', ...args);
  const on = node('phone', 'on', '--owner', PHONE_OWNER);
  assert.equal(on.status, 0, on.stdout + on.stderr);
  assert.equal(on.stdout.includes(PHONE_OWNER), false, 'the login is not printed');
  assert.equal(modeOf(path.join(lab.home, '.config', 'fleet', 'phone.json')), 0o600);
  assert.match(node('phone', 'status').stdout, /Phone switch: on\.\nPasscode: not set\./);

  const started = node('start');
  assert.equal(started.status, 0, started.stdout + started.stderr);
  assert.equal((started.stdout.match(/Tailnet address not served: Tailscale is not running/g) || []).length, 2, started.stdout);
  for (const socket of [lab.readerSocket, lab.organizerSocket]) assert.deepEqual(tcpListeners(holders(socket)[0]), []);
  const status = node('status');
  assert.equal((status.stdout.match(/The phone is switched on, but no phone address is served/g) || []).length, 2, status.stdout);
  // the flags the switch-off refuses are taken, and a kept file never names a phone address: the switch alone does
  assert.equal(lab.run('setup/transcript-reader/serve.sh', 'start', '--tailnet').status, 0);
  assert.match(fs.readFileSync(path.join(lab.root, 'setup', 'transcript-reader', 'out', `serve-settings-${lab.readerPort}.conf`), 'utf8'), /^CONN_READER_TAILNET=0\nCONN_READER_TAILNET_HTTPS=0$/m);
  assert.equal(node('stop').status, 0);

  // off again: the flags are refused as before
  assert.match(node('phone', 'off').stdout, /The phone switch is off/);
  assert.equal(lab.run('setup/transcript-reader/serve.sh', 'start', '--tailnet').status, 2);
  assert.equal(lab.run('setup/organizer-serve.sh', '--tailnet').status, 2);
});

test('with the phone on and an address but no passcode, nothing is bound and each says how to set one on the node', async (t) => {
  const lab = await makeLab();
  t.after(() => lab.stop());
  lab.env.FAKE_TAILSCALE_IP = PHONE_IP;
  // a passcode file named in the environment, or lying where the Mac keeps its own, is not the node's
  lab.env.CONN_READER_PASSCODE_FILE = path.join(lab.home, 'not-the-nodes.json');
  fs.writeFileSync(lab.env.CONN_READER_PASSCODE_FILE, '{}\n');
  assert.equal(lab.run('setup/node/node.sh', 'phone', 'on', '--owner', PHONE_OWNER).status, 0);
  const started = lab.run('setup/node/node.sh', 'start');
  assert.equal(started.status, 0, started.stdout + started.stderr);
  assert.equal((started.stdout.match(/no passcode is set\. Set one with: bash setup\/node\/node\.sh phone passcode/g) || []).length, 2, started.stdout);
  for (const socket of [lab.readerSocket, lab.organizerSocket]) assert.deepEqual(tcpListeners(holders(socket)[0]), []);
});

test('a node\'s phone is HTTPS only, so a variable that turns it or HTTPS off leaves it off for that start', async (t) => {
  const lab = await makeLab();
  t.after(() => lab.stop());
  lab.env.FAKE_TAILSCALE_IP = PHONE_IP;
  lab.env.CONN_READER_TAILNET_HTTPS = '0';
  lab.env.CONN_ORGANIZER_TAILNET = '0';
  assert.equal(lab.run('setup/node/node.sh', 'phone', 'on', '--owner', PHONE_OWNER).status, 0);
  const started = lab.run('setup/node/node.sh', 'start');
  assert.equal(started.status, 0, started.stdout + started.stderr);
  // switched on and left in, each would say it has no passcode (the test above)
  assert.doesNotMatch(started.stdout, /address not served|passcode/);
  for (const socket of [lab.readerSocket, lab.organizerSocket]) assert.deepEqual(tcpListeners(holders(socket)[0]), []);
});

test('a kept tailnet setting with the switch off serves no phone address', async (t) => {
  const lab = await makeLab();
  t.after(() => lab.stop());
  lab.env.FAKE_TAILSCALE_IP = PHONE_IP;
  fs.mkdirSync(path.join(lab.root, 'setup', 'transcript-reader', 'out'), { recursive: true });
  fs.writeFileSync(path.join(lab.root, 'setup', 'transcript-reader', 'out', `serve-settings-${lab.readerPort}.conf`), 'CONN_READER_TAILNET=1\nCONN_READER_TAILNET_HTTPS=1\n');
  const started = lab.run('setup/node/node.sh', 'start');
  assert.equal(started.status, 0, started.stdout + started.stderr);
  assert.doesNotMatch(started.stdout, /Tailnet address|HTTPS address/);
  assert.match(lab.run('setup/node/node.sh', 'status').stdout, /No TCP listener, no tailnet address\./);
  assert.match(fs.readFileSync(path.join(lab.root, 'setup', 'transcript-reader', 'out', `serve-settings-${lab.readerPort}.conf`), 'utf8'), /^CONN_READER_TAILNET=0\nCONN_READER_TAILNET_HTTPS=0$/m, 'the start read that file and keeps the address off');
});

test('the server takes a phone address beside its socket only with the switch on, and start() only with a gate', async (t) => {
  const { spawn } = require('child_process');
  const lab = await makeLab();
  t.after(() => lab.stop());
  const { start } = require('../transcript-reader/server');
  for (const gate of [undefined, {}, { protect: true }]) {
    assert.throws(() => start({ root: lab.root, port: lab.readerPort, socket: lab.readerSocket, tailnet: { ip: PHONE_IP, passcodeFile: '/nowhere', gate } }), /without the phone gate/);
  }
  assert.equal(fs.existsSync(lab.readerSocket), false);

  assert.equal(lab.run('setup/node/node.sh', 'phone', 'on', '--owner', PHONE_OWNER).status, 0);
  fs.mkdirSync(lab.nodeDir, { recursive: true, mode: 0o700 });
  const child = spawn(process.execPath, [path.join(lab.root, 'setup/transcript-reader/server.js'), '--port', String(lab.readerPort), '--root', lab.root, '--socket', lab.readerSocket, '--tailnet-ip', PHONE_IP], { env: lab.env, stdio: ['ignore', 'pipe', 'pipe'] });
  t.after(() => child.kill());
  let out = '';
  child.stderr.on('data', (chunk) => { out += chunk; });
  const served = await new Promise((resolve) => {
    const timer = setTimeout(() => resolve(false), 15000);
    child.stdout.on('data', (chunk) => { out += chunk; if (/Tailnet: not served/.test(out)) { clearTimeout(timer); resolve(true); } });
    child.on('exit', () => { clearTimeout(timer); resolve(false); });
  });
  assert.equal(served, true, out);
  assert.match(out, /Tailnet: not served, no passcode is set/);
  assert.deepEqual(tcpListeners(child.pid), []);
});
