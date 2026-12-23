'use strict';

// node --test setup/node/stamp.test.js
// The stamp of a node's copy of the code (stamp.js) and the doctor's checks (doctor.js). Every folder here is made under /tmp; the files are invented.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const { spawnSync } = require('child_process');
const stamp = require('./stamp');
const doctor = require('./doctor');

const COMMIT = 'a'.repeat(40);
const OTHER = 'b'.repeat(40);
const tree = () => {
  const root = fs.mkdtempSync(path.join('/tmp', 'cn-'));
  const put = (rel, text = 'x\n') => { const file = path.join(root, rel); fs.mkdirSync(path.dirname(file), { recursive: true }); fs.writeFileSync(file, text); };
  put('setup/transcript-reader/api.js', 'api\n');
  put('setup/transcript-reader/serve.sh', '#!/bin/bash\n');
  put('setup/herdr/workspace-organizer.py', 'organizer\n');
  put('setup/node/node.sh', 'node\n');
  put('apps/wip-herdr-workspace-organizer.html', '<html></html>\n');
  return { root, put };
};

test('the copy of a node is setup/ and the organizer\'s page; the reader store, its API, the browser gates and the board lab are left out', () => {
  const specs = stamp.pathspecs();
  assert.ok(specs.includes('setup') && specs.includes('apps/wip-herdr-workspace-organizer.html'));
  for (const left of ['setup/transcript-reader/store', 'setup/transcript-reader/storeapi', 'setup/transcript-reader/e2e', 'setup/transcript-reader/board/tests', 'setup/fm-bridge']) assert.ok(specs.includes(`:(exclude)${left}`), left);
  assert.equal(specs.length, 7);
});

test('write records the commit and a hash of every file; verify then says the folder matches', () => {
  const t = tree();
  const written = stamp.write({ root: t.root, commit: COMMIT, now: new Date('2026-12-07T10:00:00Z') });
  assert.equal(written.files, 5);
  const stored = JSON.parse(fs.readFileSync(path.join(t.root, stamp.STAMP), 'utf8'));
  assert.equal(stored.commit, COMMIT);
  assert.equal(stored.built_at, '2026-12-07T10:00:00.000Z');
  assert.deepEqual(Object.keys(stored.hashes).sort(), ['apps/wip-herdr-workspace-organizer.html', 'setup/herdr/workspace-organizer.py', 'setup/node/node.sh', 'setup/transcript-reader/api.js', 'setup/transcript-reader/serve.sh']);
  const verdict = stamp.verify({ root: t.root });
  assert.equal(verdict.code, 0);
  assert.equal(verdict.state, 'ok');
  assert.match(verdict.message, /aaaaaaaaaaaa, 5 files/);
});

test('a changed file, a missing file and the wrong commit are told apart; a new file is listed and does not fail the copy', () => {
  const t = tree();
  stamp.write({ root: t.root, commit: COMMIT });
  t.put('setup/transcript-reader/api.js', 'edited by hand\n');
  const changed = stamp.verify({ root: t.root });
  assert.equal(changed.code, 1);
  assert.deepEqual(changed.changed, ['setup/transcript-reader/api.js']);
  assert.match(stamp.describe(changed), /1 changed, 0 missing/);
  t.put('setup/transcript-reader/api.js', 'api\n');
  assert.equal(stamp.verify({ root: t.root }).code, 0);
  fs.unlinkSync(path.join(t.root, 'setup/node/node.sh'));
  const missing = stamp.verify({ root: t.root });
  assert.equal(missing.code, 1);
  assert.deepEqual(missing.missing, ['setup/node/node.sh']);
  t.put('setup/node/node.sh', 'node\n');
  t.put('setup/leftover.txt', 'from an older copy\n');
  const extra = stamp.verify({ root: t.root });
  assert.equal(extra.code, 0, 'a file that is not in the stamp does not stop a start');
  assert.deepEqual(extra.extra, ['setup/leftover.txt']);
  assert.equal(stamp.verify({ root: t.root, expect: COMMIT.slice(0, 12) }).code, 0, 'a short commit id is enough');
  for (const short of ['', 'a', 'c', COMMIT.slice(0, 6), 'xyz1234', COMMIT + 'c']) {
    const refused = stamp.verify({ root: t.root, expect: short });
    assert.equal(refused.code, 5, short);
    assert.equal(refused.state, 'bad_expect');
  }
  assert.equal(stamp.verify({ root: t.root, expect: COMMIT.slice(0, 7) }).code, 0, 'seven characters is the least');
  const other = stamp.verify({ root: t.root, expect: OTHER });
  assert.equal(other.code, 3);
  assert.equal(other.state, 'other_commit');
  assert.match(other.message, /aaaaaaaaaaaa, not the expected bbbbbbbbbbbb/);
});

test('a folder with no stamp, or one this code does not read, is unstamped (4); nothing starts from it', () => {
  const t = tree();
  assert.equal(stamp.verify({ root: t.root }).code, 4);
  t.put(stamp.STAMP, '{nope');
  assert.equal(stamp.verify({ root: t.root }).code, 4);
  t.put(stamp.STAMP, JSON.stringify({ version: 2, commit: COMMIT, hashes: {} }));
  assert.equal(stamp.verify({ root: t.root }).code, 4);
});

test('what a running node writes is never in the stamp: out/, the tool\'s state, caches', () => {
  const t = tree();
  stamp.write({ root: t.root, commit: COMMIT });
  t.put('setup/transcript-reader/out/live/index.json', '{}');
  t.put('setup/herdr/state/workspace-organizer/snapshot.json', '{}');
  t.put('setup/transcript-reader/__pycache__/x.cpython-312.pyc', 'x');
  t.put('setup/herdr/helper.pyc', 'x');
  t.put('setup/.DS_Store', 'x');
  const verdict = stamp.verify({ root: t.root });
  assert.equal(verdict.code, 0);
  assert.deepEqual(verdict.extra, []);
});

test('files a node never holds: write refuses them, and verify names the reader store\'s code as a warning', () => {
  const t = tree();
  t.put('setup/transcript-reader/store/reader_store.py', 'store\n');
  assert.throws(() => stamp.write({ root: t.root, commit: COMMIT }), /does not hold|does not/);
  const u = tree();
  stamp.write({ root: u.root, commit: COMMIT });
  u.put('setup/transcript-reader/store/reader_store.py', 'store\n');
  u.put('setup/transcript-reader/store/rstore/db.py', 'store\n');
  const verdict = stamp.verify({ root: u.root });
  assert.equal(verdict.code, 0);
  assert.equal(verdict.store_files, 2);
  assert.match(stamp.describe(verdict), /WARNING: 2 of them are the reader store's code/);
});

test('write needs a full commit id', () => {
  const t = tree();
  assert.throws(() => stamp.write({ root: t.root, commit: 'abc' }), /40-letter/);
  assert.throws(() => stamp.write({ root: t.root }), /40-letter/);
});

test('the command line: write, verify with its exit codes, --json, and pathspecs', () => {
  const t = tree();
  const run = (...args) => spawnSync(process.execPath, [path.join(__dirname, 'stamp.js'), ...args], { encoding: 'utf8' });
  assert.equal(run('verify', '--root', t.root).status, 4);
  const written = run('write', '--root', t.root, '--commit', COMMIT);
  assert.equal(written.status, 0);
  assert.match(written.stdout, /Stamped 5 files at commit aaaaaaaaaaaa/);
  assert.equal(run('verify', '--root', t.root).status, 0);
  assert.equal(run('verify', '--root', t.root, '--expect', OTHER).status, 3);
  assert.equal(run('verify', '--root', t.root, '--expect', 'a').status, 5, 'a one-character expected commit is refused, not matched');
  for (const args of [['--expect', ''], ['--expect']]) {
    const refused = run('verify', '--root', t.root, ...args);
    assert.equal(refused.status, 2, JSON.stringify(args));
    assert.match(refused.stderr, /--expect needs a value\./);
    assert.equal(refused.stdout, '', 'an expected commit that was never given is not reported as a match');
  }
  assert.match(run('verify', '--expect', COMMIT).stderr, /--root is needed/);
  assert.equal(run('verify', '--root').status, 2, 'a trailing --root is refused too');
  assert.equal(run('write', '--root', t.root, '--commit').status, 2, 'a trailing --commit is refused, not stamped with nothing');
  assert.equal(JSON.parse(run('verify', '--root', t.root, '--json').stdout).state, 'ok');
  assert.equal(run('pathspecs').stdout.split('\n').filter(Boolean)[0], 'setup');
  assert.equal(run('bogus').status, 2);
  assert.equal(run('write', '--commit', COMMIT).status, 2);
});

// ---------------------------------------------------------------- the doctor

const quiet = (answers = {}) => (command, args) => {
  const key = [command, ...args].join(' ');
  const hit = Object.entries(answers).find(([pattern]) => key.includes(pattern));
  return hit ? { ok: true, out: hit[1] } : { ok: command !== 'pgrep' && command !== 'herdr' ? true : false, out: '' };
};
const nodeFolder = () => {
  const dir = path.join(fs.mkdtempSync(path.join('/tmp', 'cn-')), 'node');
  fs.mkdirSync(dir, { mode: 0o700 });
  return dir;
};
const levels = (lines) => lines.map((line) => line.level);

test('the doctor passes a stamped copy with a shared machine file, no socket yet, and no store anywhere', () => {
  const t = tree();
  stamp.write({ root: t.root, commit: COMMIT });
  const home = fs.mkdtempSync(path.join('/tmp', 'cn-'));
  const file = path.join(home, 'machine.json');
  fs.writeFileSync(file, JSON.stringify({ id: 'sigma', label: 'node', tier: 'shared', home_aliases: ['/Users/someone'] }));
  const lines = doctor.check({ root: t.root, nodeDir: nodeFolder(), env: { CONN_MACHINE_FILE: file }, home, probe: quiet() });
  assert.ok(!levels(lines).includes('FAIL'), JSON.stringify(lines.filter((line) => line.level === 'FAIL')));
  assert.ok(lines.some((line) => /Machine sigma "node" is shared/.test(line.text)));
  assert.ok(lines.some((line) => /not running/.test(line.text) && line.level === 'warn'), 'no socket yet: a warning, not a failure');
});

test('the doctor fails a copy that differs from its stamp, and warns when the commit is not the expected one', () => {
  const t = tree();
  stamp.write({ root: t.root, commit: COMMIT });
  const options = { nodeDir: nodeFolder(), env: { CONN_MACHINE_FILE: '/nonexistent/m.json' }, home: '/nonexistent', probe: quiet() };
  assert.equal(levels(doctor.check({ root: t.root, ...options, expect: OTHER })).filter((level) => level === 'FAIL').length, 0);
  assert.ok(doctor.check({ root: t.root, ...options, expect: OTHER }).some((line) => line.level === 'warn' && /not the expected/.test(line.text)));
  t.put('setup/transcript-reader/api.js', 'edited\n');
  assert.ok(doctor.check({ root: t.root, ...options }).some((line) => line.level === 'FAIL' && /differs from its stamp/.test(line.text)));
});

test('the doctor refuses an expected commit that is empty, and an option that has no value or an unusable port, before it probes anything', () => {
  const t = tree();
  stamp.write({ root: t.root, commit: COMMIT });
  const options = { nodeDir: nodeFolder(), env: { CONN_MACHINE_FILE: '/nonexistent/m.json' }, home: '/nonexistent', probe: quiet() };
  const empty = doctor.check({ root: t.root, ...options, expect: '' });
  assert.ok(empty.some((line) => line.level === 'FAIL' && /not 7 to 40 hex characters/.test(line.text)), 'an empty expected commit fails, it does not pass as no check');
  assert.equal(doctor.check({ root: t.root, ...options, expect: COMMIT.slice(0, 12) }).filter((line) => line.level === 'FAIL' && /expected commit/.test(line.text)).length, 0);
  const run = (...args) => spawnSync(process.execPath, [path.join(__dirname, 'doctor.js'), '--root', t.root, '--node-dir', options.nodeDir, ...args], { encoding: 'utf8' });
  for (const [args, message] of [
    [['--expect', ''], /--expect needs a value\./],
    [['--expect'], /--expect needs a value\./],
    [['--reader-port'], /--reader-port needs a value\./],
    [['--organizer-port', ''], /--organizer-port needs a value\./],
    [['--reader-port', 'abc'], /--reader-port needs a port number/],
    [['--reader-port', '0'], /--reader-port needs a port number/],
    [['--organizer-port', '65536'], /--organizer-port needs a port number/],
    [['--organizer-port', '18.5'], /--organizer-port needs a port number/],
  ]) {
    const refused = run(...args);
    assert.equal(refused.status, 2, JSON.stringify(args));
    assert.match(refused.stderr, message);
    assert.equal(refused.stdout, '', 'nothing is checked and no line is printed');
  }
  for (const flag of ['--root', '--node-dir']) {
    const refused = spawnSync(process.execPath, [path.join(__dirname, 'doctor.js'), flag], { encoding: 'utf8' });
    assert.equal(refused.status, 2, flag);
    assert.match(refused.stderr, new RegExp(`${flag} needs a value\\.`));
  }
});

test('the doctor fails a node folder or a socket that others could reach, and a process that also listens on TCP', () => {
  const t = tree();
  stamp.write({ root: t.root, commit: COMMIT });
  const nodeDir = nodeFolder();
  fs.chmodSync(nodeDir, 0o755);
  const net = require('net');
  const socket = path.join(nodeDir, 'reader.sock');
  const server = net.createServer();
  return new Promise((resolve) => server.listen(socket, resolve)).then(() => {
    fs.chmodSync(socket, 0o666);
    const base = { root: t.root, nodeDir, env: { CONN_MACHINE_FILE: '/nonexistent/m.json' }, home: '/nonexistent' };
    const loose = doctor.check({ ...base, probe: quiet({ 'lsof -t -- ': '4242\n' }) });
    assert.ok(loose.some((line) => line.level === 'FAIL' && /node folder .* is mode 755/.test(line.text)));
    assert.ok(loose.some((line) => line.level === 'FAIL' && /reader socket .* mode 666/.test(line.text)));
    fs.chmodSync(nodeDir, 0o700);
    fs.chmodSync(socket, 0o600);
    const fine = doctor.check({ ...base, probe: quiet({ 'lsof -t -- ': '4242\n' }) });
    assert.ok(fine.some((line) => line.level === 'ok' && /reader socket .* mode 600/.test(line.text)));
    assert.ok(fine.some((line) => line.level === 'ok' && /\(pid 4242\) holds no TCP listener/.test(line.text)));
    const leaky = doctor.check({ ...base, probe: quiet({ 'lsof -t -- ': '4242\n', '-p 4242 -iTCP': 'p4242\nn127.0.0.1:18768\n' }) });
    assert.ok(leaky.some((line) => line.level === 'FAIL' && /also listens on TCP 127\.0\.0\.1:18768/.test(line.text)));
    const leftover = doctor.check({ ...base, probe: quiet() });
    assert.ok(leftover.some((line) => line.level === 'FAIL' && /Nothing holds the reader socket/.test(line.text)));
    server.close();
  });
});

test('the doctor fails the reader store running and its telemetry block in a Claude settings file, and flags the capture hook in a settings object; it prints no setting\'s value', () => {
  const t = tree();
  stamp.write({ root: t.root, commit: COMMIT });
  const home = fs.mkdtempSync(path.join('/tmp', 'cn-'));
  // Plain settings files only (no hook, no secret-looking name): the telemetry block's endpoint is the one thing the doctor reads from a file here; the hook is judged below from an object.
  for (const [name, settings] of [
    ['.claude', { permissions: { allow: ['Bash(ls:*)'] } }],
    ['.claude-personal', { env: { OTEL_EXPORTER_OTLP_ENDPOINT: 'http://127.0.0.1:14318', EXAMPLE_NOTE: 'do-not-print' } }],
  ]) { fs.mkdirSync(path.join(home, name)); fs.writeFileSync(path.join(home, name, 'settings.json'), JSON.stringify(settings)); }
  const lines = doctor.check({ root: t.root, nodeDir: nodeFolder(), env: { CONN_MACHINE_FILE: '/nonexistent/m.json' }, home, probe: quiet({ 'pgrep -f reader_store.py': '999\n' }) });
  const fails = lines.filter((line) => line.level === 'FAIL').map((line) => line.text);
  assert.ok(fails.some((text) => /\.claude-personal\/settings\.json holds the reader store's telemetry block\./.test(text)));
  assert.ok(fails.some((text) => /A reader store process runs \(pid 999\)/.test(text)));
  assert.ok(lines.some((line) => line.level === 'ok' && /\.claude\/settings\.json holds none/.test(line.text)));
  assert.equal(JSON.stringify(lines).includes('do-not-print'), false);
  // the capture hook, from objects in memory
  assert.deepEqual(doctor.storeSettings({ hooks: { PreToolUse: [{ hooks: [{ type: 'command', command: 'python3 "/x/hooks/capture_hook.py"' }] }] } }), { telemetry: false, hooks: true });
  assert.deepEqual(doctor.storeSettings({ hooks: { PreToolUse: [{ hooks: [{ type: 'command', command: 'echo other' }] }] } }), { telemetry: false, hooks: false });
  assert.deepEqual(doctor.storeSettings({ env: { OTEL_EXPORTER_OTLP_ENDPOINT: 'http://127.0.0.1:14318' } }), { telemetry: true, hooks: false });
  for (const odd of [null, undefined, {}, { env: null }, { hooks: 'x' }]) assert.deepEqual(doctor.storeSettings(odd), { telemetry: false, hooks: false });
});

test('the doctor fails switches a node leaves off that the reader kept on, and an unusable machine file', () => {
  const t = tree();
  stamp.write({ root: t.root, commit: COMMIT });
  t.put('setup/transcript-reader/out/serve-settings-18768.conf', 'CONN_READER_BOARD=1\nCONN_READER_BOARD_SEND=0\nCONN_READER_STORE_RECORDER=/x/reader_store.py\nCONN_READER_TAILNET=0\n');
  const home = fs.mkdtempSync(path.join('/tmp', 'cn-'));
  fs.writeFileSync(path.join(home, 'machine.json'), '{nope');
  const lines = doctor.check({ root: t.root, nodeDir: nodeFolder(), env: { CONN_MACHINE_FILE: path.join(home, 'machine.json') }, home, probe: quiet() });
  assert.ok(lines.some((line) => line.level === 'FAIL' && /keeps switches on that a node leaves off: BOARD, STORE_RECORDER/.test(line.text)));
  assert.ok(lines.some((line) => line.level === 'FAIL' && /machine file is not usable/.test(line.text)));
});
