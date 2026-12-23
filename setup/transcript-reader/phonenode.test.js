'use strict';

// node --test setup/transcript-reader/phonenode.test.js
// The phone listeners of a node, really bound: HTTPS only, the gate in front of the sign-in on the reader and on the organizer, and the node's socket as it was.
// It binds loopback TCP ports (standing in for the Tailscale address) and writes a scratch passcode file and certificate, so it does nothing unless it is asked by
// name AND with CONN_TEST_PHONE_LISTENERS=1, on a machine where both are all right, never on a shared machine or one whose security software
// treats such files as an attack. setup/node/test.sh leaves it out. No Tailscale is run or asked: the gate's whois is a function here.
//   CONN_TEST_PHONE_LISTENERS=1 node --test setup/transcript-reader/phonenode.test.js

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const http = require('http');
const https = require('https');
const { execFileSync } = require('child_process');
const path = require('path');
const { makeLab, freePort } = require('../node/lab');
const { start } = require('./server');
const tailnetLane = require('./tailnet');
const { phoneGate } = require('./phonewire');
const organizer = require('../herdr-organizer/api');
const organizerPhone = require('../herdr-organizer/phone');

const ASKED = process.env.CONN_TEST_PHONE_LISTENERS === '1';
const bound = (name, run) => test(name, { skip: !ASKED && 'set CONN_TEST_PHONE_LISTENERS=1 to let it bind ports and write scratch files' }, run);

const PASSCODE = 'lab-passcode-1';
const WORDS = { where: 'server', passcodeCommand: 'node.sh phone passcode' };
const NAVIGATE = { 'sec-fetch-site': 'none', 'sec-fetch-mode': 'navigate', 'sec-fetch-dest': 'document' };
// The real gate with the phone on: a caller on loopback is not a Tailscale address, so it is refused whatever it sends.
const realGate = () => phoneGate({ read: () => ({ on: true, owner: 'owner@example.invalid' }), whois: async () => '{}', own: () => [], log: () => {} });
// A stand-in that lets everyone by, to look at what is behind the gate.
const openGate = { protect: (handler) => handler };

// One request over TLS to the loopback stand-in, as a phone makes it to the machine's name (here "localhost", the scratch certificate's).
function ask(port, { path: target = '/', method = 'GET', headers = {}, body, ca, plain = false } = {}) {
  const payload = body === undefined ? undefined : JSON.stringify(body);
  return new Promise((resolve, reject) => {
    const req = (plain ? http : https).request({ host: '127.0.0.1', port, path: target, method, ...(plain ? {} : { ca, servername: 'localhost' }), headers: { host: `localhost:${port}`, ...headers, ...(payload ? { 'content-type': 'application/json', 'content-length': Buffer.byteLength(payload) } : {}) } }, (res) => {
      let raw = '';
      res.on('data', (chunk) => { raw += chunk; });
      res.on('end', () => resolve({ status: res.statusCode, headers: res.headers, raw }));
    });
    req.on('error', reject);
    if (payload) req.write(payload);
    req.end();
  });
}
const signIn = (port, ca, route) => ask(port, { ca, path: route, method: 'POST', headers: { origin: `https://localhost:${port}`, 'sec-fetch-site': 'same-origin' }, body: { passcode: PASSCODE, next: '/' } });

async function node(t) {
  const lab = await makeLab();
  t.after(() => lab.stop());
  fs.mkdirSync(lab.nodeDir, { recursive: true, mode: 0o700 });
  const passcodeFile = path.join(lab.nodeDir, 'phone', 'passcode.json');
  fs.mkdirSync(path.dirname(passcodeFile), { mode: 0o700 });
  await tailnetLane.writePasscodeFile(passcodeFile, PASSCODE);
  const certFile = path.join(lab.nodeDir, 'phone', 'localhost.crt');
  const keyFile = path.join(lab.nodeDir, 'phone', 'localhost.key');
  execFileSync('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', keyFile, '-out', certFile, '-days', '2', '-subj', '/CN=localhost', '-addext', 'subjectAltName=DNS:localhost'], { stdio: 'ignore', timeout: 30000 });
  return { lab, passcodeFile, secure: { host: 'localhost', certFile, keyFile }, ca: fs.readFileSync(certFile) };
}

async function reader(t, gate, { certificate = true } = {}) {
  const made = await node(t);
  const { lab, passcodeFile, secure } = made;
  const plainPort = await freePort();
  const phonePort = await freePort();
  const server = await start({
    root: lab.root, port: lab.readerPort, socket: lab.readerSocket, worker: false, watch: false, offlineCopies: false, env: lab.env,
    tailnet: { ip: '127.0.0.1', port: plainPort, passcodeFile, gate, words: WORDS, ...(certificate ? { https: { ...secure, port: phonePort } } : {}) },
  });
  t.after(() => server.close());
  return { ...made, server, phonePort, plainPort };
}

bound('a node serves its phone over HTTPS only, and without a certificate not at all', async (t) => {
  const served = await reader(t, openGate);
  assert.equal(served.server.tailnetError, null);
  assert.equal(served.server.tailnet.port, undefined);
  await assert.rejects(ask(served.plainPort, { plain: true }), /ECONNREFUSED/);
  await served.server.close();
  const none = await reader(t, openGate, { certificate: false });
  assert.equal(none.server.tailnet, null);
  assert.match(none.server.tailnetError, /HTTPS only/);
  await assert.rejects(ask(none.plainPort, { plain: true }), /ECONNREFUSED/);
});

bound('the reader\'s phone listener answers a refused caller with one 403, before the sign-in, and the socket is untouched', async (t) => {
  const { lab, ca, phonePort } = await reader(t, realGate());
  for (const request of [{ headers: NAVIGATE }, { path: '/setup/transcript-reader/launch', headers: NAVIGATE }, { path: '/api/transcript-reader/state' }]) {
    const res = await ask(phonePort, { ...request, ca });
    assert.deepEqual([res.status, res.raw], [403, 'Not available\n'], request.path);
    assert.equal(res.headers['set-cookie'], undefined);
  }
  const signed = await signIn(phonePort, ca, '/transcript-reader/signin');
  assert.equal(signed.status, 403);
  assert.equal(signed.headers['set-cookie'], undefined, 'the right passcode opens nothing for a refused caller');
  assert.equal((await lab.readerToken(lab.readerPort)).page.status, 200, 'the owner\'s own socket has no gate');
});

bound('behind the gate the phone listener asks for the node\'s passcode, in the node\'s words, and a stop leaves nothing', async (t) => {
  const { lab, ca, server, phonePort } = await reader(t, openGate);
  const page = await ask(phonePort, { ca, headers: NAVIGATE });
  assert.equal(page.status, 401);
  assert.match(page.raw, /Enter the passcode set on the server\./);
  assert.doesNotMatch(page.raw, /laptop/);
  const signed = await signIn(phonePort, ca, '/transcript-reader/signin');
  assert.equal(signed.status, 200, signed.raw);
  assert.match(String(signed.headers['set-cookie']), /; Secure/);
  const cookie = String(signed.headers['set-cookie']).split(';')[0];
  const reading = await ask(phonePort, { ca, path: '/setup/transcript-reader/out/live/index.html', headers: { ...NAVIGATE, cookie } });
  assert.equal(reading.status, 200);
  assert.match(reading.raw, /LAB PAGE/);
  await server.close();
  assert.equal(fs.existsSync(lab.readerSocket), false);
  await assert.rejects(ask(phonePort, { ca }), /ECONNREFUSED/);
});

bound('the organizer\'s phone listener is HTTPS only and stands behind the same gate', async (t) => {
  const { lab, passcodeFile, secure, ca } = await node(t);
  for (const [gate, status] of [[realGate(), 403], [openGate, 401]]) {
    const port = await freePort();
    const tailnet = { ip: '127.0.0.1', port, passcodeFile, words: WORDS, https: secure };
    const api = organizer.create({ root: lab.root, port: lab.organizerPort, env: lab.env, tailnet });
    const listening = await organizerPhone.listen({ root: lab.root, api, tailnet, port: lab.organizerPort, gate });
    assert.equal(listening.error, undefined);
    try {
      const res = await ask(port, { ca, path: organizer.PAGE_PATH, headers: NAVIGATE });
      assert.equal(res.status, status);
      if (status === 403) assert.equal(res.raw, 'Not available\n');
      else assert.match(res.raw, /Enter the passcode set on the server\./);
    } finally { listening.close(); }
  }
  const port = await freePort();
  const plain = { ip: '127.0.0.1', port, passcodeFile, words: WORDS };
  const api = organizer.create({ root: lab.root, port: lab.organizerPort, env: lab.env, tailnet: plain });
  assert.match((await organizerPhone.listen({ root: lab.root, api, tailnet: plain, port: lab.organizerPort, gate: openGate })).error, /HTTPS only/);
});
