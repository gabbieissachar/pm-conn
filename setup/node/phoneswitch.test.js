'use strict';

// node --test setup/node/phoneswitch.test.js
// The phone switch of a node (phoneswitch.js) and what the doctor says about the phone. Files are made in a temp folder; the passcode file is never written (the doctor is
// handed what a stat of it would answer). No server, socket or port.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const phone = require('./phoneswitch');
const doctor = require('./doctor');
const { tmp } = require('./lab');

const OWNER = 'owner@example.invalid';
const SHARED = { id: 'labn', label: 'lab node', tier: 'shared' };

function home(t, machine = SHARED) {
  const base = tmp('cp-');
  t.after(() => fs.rmSync(base, { recursive: true, force: true }));
  const machineFile = path.join(base, 'machine.json');
  fs.writeFileSync(machineFile, JSON.stringify(machine));
  const env = { CONN_MACHINE_FILE: machineFile };
  const file = path.join(base, '.config', 'fleet', 'phone.json');
  const write = (text, mode = 0o600) => { fs.mkdirSync(path.dirname(file), { recursive: true }); fs.writeFileSync(file, text); fs.chmodSync(file, mode); };
  return { base, env, file, write, options: { env, home: base } };
}

test('the switch is off with no file, and on only after `on` names a login', (t) => {
  const h = home(t);
  assert.deepEqual(phone.readSwitch(h.options), { on: false, owner: null, error: null });
  assert.equal(phone.phoneOn(h.options), false);
  phone.turnOn('Owner@Example.Invalid', h.options);
  assert.deepEqual(phone.readSwitch(h.options), { on: true, owner: OWNER, error: null });
  assert.equal(phone.phoneOn(h.options), true);
  assert.equal(fs.statSync(h.file).mode & 0o777, 0o600);
  assert.equal(phone.turnOff(h.options), true);
  assert.equal(phone.turnOff(h.options), false);
  assert.equal(phone.phoneOn(h.options), false);
});

test('a switch file that is not exactly an on switch of this account is off, and says why', (t) => {
  const h = home(t);
  for (const [text, why] of [
    ['', /not readable JSON/], ['{"on":true', /not readable JSON/], ['null', /does not say/], ['[]', /does not say/], ['{"owner":"owner@example.invalid"}', /does not say/],
    ['{"on":"true","owner":"owner@example.invalid"}', /does not say/], ['{"on":true}', /no usable owner/], ['{"on":true,"owner":""}', /no usable owner/],
    ['{"on":true,"owner":"two words"}', /no usable owner/], ['{"on":true,"owner":"tagged-devices"}', /no usable owner/], [' '.repeat(5000), /too large/],
  ]) {
    h.write(text);
    const state = phone.readSwitch(h.options);
    assert.deepEqual([state.on, state.owner], [false, null], text.slice(0, 60));
    assert.match(state.error, why, text.slice(0, 60));
  }
  const good = JSON.stringify({ on: true, owner: OWNER });
  h.write(good, 0o666);
  assert.match(phone.readSwitch(h.options).error, /written by others/);
  h.write(good);
  assert.match(phone.readSwitch({ ...h.options, uid: process.getuid() + 1 }).error, /another account/);
  const real = path.join(h.base, 'real.json');
  fs.renameSync(h.file, real);
  fs.symlinkSync(real, h.file);
  assert.match(phone.readSwitch(h.options).error, /not a plain file/);
});

test('a private machine has no phone switch: `on` is refused and a file there does nothing', (t) => {
  const h = home(t, { id: 'mac', tier: 'private' });
  assert.throws(() => phone.turnOn(OWNER, h.options), /private/);
  h.write(JSON.stringify({ on: true, owner: OWNER }));
  assert.equal(phone.phoneOn(h.options), false);
});

test('`on` needs a plain login', (t) => {
  const h = home(t);
  for (const login of [undefined, '', '  ', 'two words', 'tagged-devices', '--force x']) assert.throws(() => phone.turnOn(login, h.options), /--owner/, String(login));
  assert.equal(fs.existsSync(h.file), false);
});

test('the phone\'s passcode and certificate are in the node folder', () => {
  assert.deepEqual(phone.phonePaths('/n'), { folder: '/n/phone', passcode: '/n/phone/passcode.json', certDir: '/n/phone/cert' });
  assert.equal(phone.nodeDir({ CONN_NODE_DIR: '/x' }, '/home/a'), '/x');
  assert.equal(phone.nodeDir({}, '/home/a'), '/home/a/.local/state/conn-node');
});

// ---------------------------------------------------------------- the doctor

// The doctor's lines about listeners and the phone, with lsof and stat answered by the test.
function doctorLines(h, { holds = {}, port = [], peerPid = 11, passcode = { mode: 0o600, uid: process.getuid(), size: 100 }, folder = { mode: 0o700, uid: process.getuid(), size: 1 }, tailscale = '/usr/bin/tailscale' } = {}) {
  const nodeDir = path.join(h.base, 'node');
  fs.mkdirSync(nodeDir, { recursive: true, mode: 0o700 });
  const probe = (command, args) => {
    if (command !== 'lsof') return { ok: command !== 'pgrep', out: '' };
    if (args[0] === '-t') return { ok: true, out: '' + (args[2].endsWith('reader.sock') ? 11 : args[2].endsWith('organizer.sock') ? 22 : peerPid) + '\n' };
    const names = args.includes('-p') ? holds[args[args.indexOf('-p') + 1]] || [] : port;
    return { ok: true, out: names.map((name) => 'n' + name).join('\n') };
  };
  // the sockets are plain files here, so their own lines fail; the lines looked at are the listeners' and the phone's
  for (const name of ['reader.sock', 'organizer.sock', 'peer.sock']) fs.writeFileSync(path.join(nodeDir, name), '');
  const stat = (file) => (file.endsWith('passcode.json') ? passcode : folder);
  return doctor.check({ root: h.base, nodeDir, env: h.env, home: h.base, probe, stat, findTailscale: () => tailscale })
    .filter((line) => /TCP|phone|Phone|passcode|tailscale/.test(line.text));
}
const failed = (lines) => lines.filter((line) => line.level === 'FAIL').map((line) => line.text);
const TAILNET = ['100.101.102.103:8443'];  // the reader's phone address: HTTPS only
const PLAIN = '100.101.102.103:18768';

test('doctor, phone off: any TCP listener of a node server is a failure, the phone\'s address too', (t) => {
  const h = home(t);
  const clean = doctorLines(h);
  assert.deepEqual(failed(clean), []);
  assert.ok(clean.some((line) => /The phone is switched off/.test(line.text)));
  assert.match(failed(doctorLines(h, { holds: { 11: TAILNET } })).join('\n'), /reader \(pid 11\) also listens on TCP 100\.101\.102\.103:8443/);
  assert.match(failed(doctorLines(h, { port: ['100.101.102.103:18767'] })).join('\n'), /Something listens on TCP/);
});

test('doctor, phone on: the Tailscale address on the node\'s ports is right, and nothing else is', (t) => {
  const h = home(t);
  phone.turnOn(OWNER, h.options);
  const served = doctorLines(h, { holds: { 11: TAILNET, 22: ['100.101.102.103:18767'] }, port: ['100.101.102.103:18767'] });
  assert.deepEqual(failed(served), []);
  assert.ok(served.some((line) => /reader \(pid 11\) listens on the phone's address/.test(line.text)));
  assert.equal(served.map((line) => line.text).join('\n').includes(OWNER), false, 'the login is never printed');
  for (const [holds, why] of [
    [{ 11: ['127.0.0.1:18768'] }, /also listens on TCP 127\.0\.0\.1:18768/], [{ 11: ['*:18768'] }, /also listens on TCP \*:18768/], [{ 11: ['0.0.0.0:8443'] }, /also listens/],
    [{ 11: ['100.101.102.103:9999'] }, /also listens/], [{ 11: ['100.200.1.1:8443'] }, /also listens/], [{ 11: [PLAIN] }, /also listens on TCP 100\.101\.102\.103:18768/], [{ 22: ['100.101.102.103:18768'] }, /organizer \(pid 22\) also listens/],
  ]) assert.match(failed(doctorLines(h, { holds })).join('\n'), why);
  assert.match(failed(doctorLines(h, { peerPid: 33, holds: { 33: TAILNET } })).join('\n'), /peer lane \(pid 33\) also listens/, 'a process that is not the reader has no phone address');
  assert.match(failed(doctorLines(h, { port: ['*:18767'] })).join('\n'), /Something listens on TCP \*:18767/);
  assert.match(failed(doctorLines(h, { port: [PLAIN] })).join('\n'), /Something listens on TCP 100\.101\.102\.103:18768/, 'a plain page on the reader\'s port is someone else\'s');
  const quiet = doctorLines(h);
  assert.deepEqual(quiet.filter((line) => line.level === 'warn' && /serves no phone address/.test(line.text)).map((line) => /\(pid (\d+)\)/.exec(line.text)[1]), ['11', '22'], 'once for each process');
});

test('doctor, phone on: a missing passcode warns, a readable one and a missing tailscale fail', (t) => {
  const h = home(t);
  phone.turnOn(OWNER, h.options);
  assert.ok(doctorLines(h, { passcode: null }).some((line) => line.level === 'warn' && /No passcode is set/.test(line.text)));
  for (const options of [{ passcode: { mode: 0o644, uid: process.getuid(), size: 100 } }, { folder: { mode: 0o755, uid: process.getuid(), size: 1 } }, { passcode: { mode: 0o600, uid: process.getuid() + 1, size: 100 } }]) {
    assert.match(failed(doctorLines(h, options)).join('\n'), /passcode file is mode/);
  }
  assert.match(failed(doctorLines(h, { tailscale: null })).join('\n'), /every phone is refused/);
});

test('doctor: a switch file that cannot be used is a failure, and the phone counts as off', (t) => {
  const h = home(t);
  h.write('{', 0o600);
  const lines = doctorLines(h);
  assert.match(failed(lines).join('\n'), /phone switch file is not usable/);
  assert.ok(lines.some((line) => /The phone is switched off/.test(line.text)));
});
