'use strict';

// node --test setup/transcript-reader/phonewire.test.js
// The wiring of the phone gate (phonewire.js): which tailscale is asked, how, and the gate built from it. The command runner is a function in the test: no real tailscale
// is run, no socket or port is opened.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const wire = require('./phonewire');

const OWNER = 'owner@example.invalid';
const ADDR = '100.101.102.103';
const answer = (login) => JSON.stringify({ Node: { ID: 1 }, UserProfile: { LoginName: login } });

test('tailscale is taken from PATH, else from the Mac app, else it is not there', (t) => {
  const base = fs.mkdtempSync(path.join(os.tmpdir(), 'cn-ts-'));
  t.after(() => fs.rmSync(base, { recursive: true, force: true }));
  const onPath = path.join(base, 'bin');
  const app = path.join(base, 'app');
  for (const dir of [onPath, app]) { fs.mkdirSync(dir); fs.writeFileSync(path.join(dir, 'tailscale'), '#!/bin/sh\nexit 1\n', { mode: 0o755 }); }
  assert.equal(wire.tailscaleBin({ PATH: `/nowhere:${onPath}` }, path.join(app, 'tailscale')), path.join(onPath, 'tailscale'));
  assert.equal(wire.tailscaleBin({ PATH: '/nowhere' }, path.join(app, 'tailscale')), path.join(app, 'tailscale'));
  assert.equal(wire.tailscaleBin({ PATH: '.:bin' }, path.join(base, 'missing')), null, 'a relative folder on PATH is not searched');
  fs.chmodSync(path.join(onPath, 'tailscale'), 0o644);
  assert.equal(wire.tailscaleBin({ PATH: onPath }, path.join(base, 'missing')), null, 'a file that cannot be run is not taken');
});

test('whois asks `tailscale whois --json <address>`, and a failure rejects', async () => {
  const calls = [];
  const whois = wire.whoisWith({ bin: () => '/usr/bin/tailscale', exec: (command, args, options, done) => { calls.push([command, args, options.timeout > 0, options.maxBuffer]); done(null, answer(OWNER)); } });
  assert.equal(await whois(ADDR), answer(OWNER));
  assert.deepEqual(calls, [['/usr/bin/tailscale', ['whois', '--json', ADDR], true, 65536]]);
  await assert.rejects(wire.whoisWith({ bin: () => '/usr/bin/tailscale', exec: (command, args, options, done) => done(new Error('exit 1'), '') })(ADDR), /exit 1/);
  await assert.rejects(wire.whoisWith({ bin: () => null, exec: () => assert.fail('nothing to run') })(ADDR), /not found/);
});

test('this machine\'s addresses are every address of every interface', () => {
  assert.deepEqual(wire.ownAddresses(() => ({ lo: [{ address: '127.0.0.1' }, { address: '::1' }], tailscale0: [{ address: '100.99.98.97' }], down: undefined })), ['127.0.0.1', '::1', '100.99.98.97']);
  assert.ok(wire.ownAddresses().every((address) => typeof address === 'string'));
});

const fakeRes = () => { const res = { statusCode: 200, body: '', setHeader() {}, end(text) { res.body = text || ''; } }; return res; };
const ask = async (gate, remoteAddress) => { let ran = false; const res = fakeRes(); await gate.protect(() => { ran = true; })({ socket: { remoteAddress } }, res); return { ran, status: res.statusCode }; };

test('the gate lets in the owner of the switch from another device, refuses this machine, and shuts when the switch goes off', async () => {
  let state = { on: true, owner: OWNER };
  const lines = [];
  const gate = wire.phoneGate({ whois: async () => answer(OWNER), own: () => ['100.99.98.97'], read: () => state, log: (line) => lines.push(line) });
  assert.deepEqual(await ask(gate, ADDR), { ran: true, status: 200 });
  assert.deepEqual(await ask(gate, '100.99.98.97'), { ran: false, status: 403 });
  state = { on: false, owner: null };
  assert.deepEqual(await ask(gate, ADDR), { ran: false, status: 403 }, 'the kept verdict does not outlive the switch');
  assert.match(lines[0], /^\d{4}-\d\d-\d\dT\S+ phone gate refused: own-address from 100\.99\.98\.97$/);
  assert.match(lines[1], /owner-not-set/);
});

test('refusals are at most 30 log lines a minute', () => {
  const lines = [];
  let time = 0;
  const log = wire.limited((line) => lines.push(line), () => time);
  for (let i = 0; i < 100; i += 1) log('refused');
  assert.equal(lines.length, 30);
  time = 60000;
  log('refused');
  assert.equal(lines.length, 31);
});
