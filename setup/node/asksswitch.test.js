'use strict';

// node --test setup/node/asksswitch.test.js
// Whether a node takes Claude's asks (asksswitch.js), and what the doctor says about that and about the hook in Claude's settings (doctor.js). Files are made in a temp
// folder, and no settings.json with a hook in it is one of them: some security software takes such a file for an attack, so the
// doctor's judgement of a hook is tried on objects. No server, socket or port.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const asks = require('./asksswitch');
const doctor = require('./doctor');
const { tmp } = require('./lab');

const SHARED = { id: 'labn', label: 'lab node', tier: 'shared' };
const HOOK = (root) => path.join(root, 'setup', 'transcript-reader', 'hooks', 'permission-hook.py');
const WAIT = require('../transcript-reader/hooks/ask-hold.json').away_hold_seconds;

function home(t, machine = SHARED) {
  const base = tmp('as-');
  t.after(() => fs.rmSync(base, { recursive: true, force: true }));
  const machineFile = path.join(base, 'machine.json');
  fs.writeFileSync(machineFile, JSON.stringify(machine));
  const env = { CONN_MACHINE_FILE: machineFile };
  const file = path.join(base, '.config', 'fleet', 'asks.json');
  const write = (text, mode = 0o600) => { fs.mkdirSync(path.dirname(file), { recursive: true }); fs.writeFileSync(file, text); fs.chmodSync(file, mode); };
  const settings = (folder, value) => { const dir = path.join(base, folder); fs.mkdirSync(dir, { recursive: true }); fs.writeFileSync(path.join(dir, 'settings.json'), JSON.stringify(value)); };
  return { base, env, file, write, settings, options: { env, home: base } };
}

test('the switch is off with no file, on after `on`, and off again after `off`', (t) => {
  const h = home(t);
  assert.deepEqual(asks.readSwitch(h.options), { on: false, error: null });
  assert.equal(asks.asksOn(h.options), false);
  asks.turnOn(h.options);
  assert.deepEqual(asks.readSwitch(h.options), { on: true, error: null });
  assert.equal(asks.asksOn(h.options), true);
  assert.equal(fs.statSync(h.file).mode & 0o777, 0o600);
  assert.equal(asks.turnOff(h.options), true);
  assert.equal(asks.turnOff(h.options), false);
  assert.equal(asks.asksOn(h.options), false);
});

test('a switch file that is not exactly an on switch of this account is off, and says why', (t) => {
  const h = home(t);
  for (const [text, why] of [['', /not readable JSON/], ['null', /does not say/], ['[]', /does not say/], ['{"on":"true"}', /does not say/], ['{"on":1}', /does not say/], [' '.repeat(5000), /too large/]]) {
    h.write(text);
    const state = asks.readSwitch(h.options);
    assert.equal(state.on, false, text.slice(0, 40));
    assert.match(state.error, why, text.slice(0, 40));
  }
  h.write('{"on":true}', 0o662);
  assert.match(asks.readSwitch(h.options).error, /written by others/);
  h.write('{"on":true}');
  assert.match(asks.readSwitch({ ...h.options, uid: process.getuid() + 1 }).error, /another account/);
});

test('a private machine has no such switch: `on` is refused and a file there does nothing', (t) => {
  const h = home(t, { id: 'mac', tier: 'private' });
  assert.throws(() => asks.turnOn(h.options), /private/);
  h.write('{"on":true}');
  assert.equal(asks.asksOn(h.options), false);
});

// What the doctor says about the asks, with a made-up copy of the code and no process to look at.
const said = (h, root) => doctor.check({ root, nodeDir: path.join(h.base, 'node'), env: h.env, home: h.base, probe: () => ({ ok: false, out: '' }), findTailscale: () => null })
  .filter((line) => /asks|permission hook/i.test(line.text) && !/keeps? .*switch/i.test(line.text)).map((line) => `${line.level} ${line.text}`);
const entry = (root, wait = WAIT + 60, timeout = WAIT + 90) => ({ type: 'command', command: `python3 -I ${HOOK(root)} hook --wait ${wait}`, timeout });
const withHook = (hook) => ({ hooks: { PermissionRequest: [{ matcher: '*', hooks: [hook] }] } });

test('the doctor says the asks are off, and nothing about hooks then', (t) => {
  const h = home(t);
  h.settings('.claude', {});
  assert.deepEqual(said(h, path.join(h.base, 'copy')), ['ok Claude\'s asks are off: this node takes no permission ask, question or plan.']);
});

test('switched on, the doctor looks in each Claude config folder and says which has no hook', (t) => {
  const h = home(t);
  const root = path.join(h.base, 'copy');
  asks.turnOn(h.options);
  h.settings('.claude', {});
  h.settings('.claude-two', { model: 'x' });
  const lines = said(h, root);
  assert.match(lines[0], /^ok Claude's asks are on/);
  assert.ok(lines.some((line) => /^warn .*\.claude\/settings\.json has no permission hook/.test(line)), lines.join('\n'));
  assert.ok(lines.some((line) => /^warn .*\.claude-two\/settings\.json has no permission hook/.test(line)), lines.join('\n'));
});

test('what the doctor says of a folder\'s hook: there, missing, an older entry, or another copy of the code', () => {
  const root = '/made/up/conn';
  const at = { file: '/made/up/.claude/settings.json', folder: '/made/up/.claude', script: HOOK(root), hold: WAIT };
  const line = (settings) => doctor.askHookLine(settings, at);
  assert.deepEqual(line(withHook(entry(root))), { level: 'ok', text: `${at.file} has the permission hook.` });
  for (const nothing of [{}, null, { hooks: 'x' }, { hooks: { PermissionRequest: 'x' } }, withHook({ type: 'command', command: 'python3 notify.py' })]) {
    const said = line(nothing);
    assert.equal(said.level, 'warn', JSON.stringify(nothing));
    assert.match(said.text, /has no permission hook.*install --config-dir \/made\/up\/\.claude --apply/, JSON.stringify(nothing));
  }
  for (const old of [entry(root, 630, 660), entry(root, WAIT + 60, 660), entry(root, 630, WAIT + 90), { type: 'command', command: `python3 -I ${HOOK(root)} hook` }]) {
    const said = line(withHook(old));
    assert.equal(said.level, 'warn');
    assert.match(said.text, /has an older entry of the permission hook/, JSON.stringify(old));
  }
  const other = line(withHook(entry('/made/up/elsewhere')));
  assert.equal(other.level, 'warn');
  assert.match(other.text, /runs the permission hook of another copy/);
});

test('a switch file that cannot be used is a failure the doctor names', (t) => {
  const h = home(t);
  h.write('{"on":true}', 0o662);
  assert.match(said(h, path.join(h.base, 'copy'))[0], /^FAIL .*asks switch file is not usable/);
});
