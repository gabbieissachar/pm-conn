'use strict';

// node --test setup/node/homealias-api.test.js
// The home folder as one folder under both of its spellings, in the reader's file routes (api.js with homeAliases, homealias.js): a node whose home is /home/<name> and
// whose transcripts also name it /Users/<name>. Nothing here relies on a link between them: the folders are a temp home and a spelling that does not exist on this machine.

const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('crypto');
const fs = require('fs');
const http = require('http');
const os = require('os');
const path = require('path');
const { create, TOKEN_HEADER } = require('../transcript-reader/api');
const { readMachine } = require('./machine');

// These tests serve the reader's API on a loopback port of the system's choosing, so a shared machine (where every account can reach loopback) skips them, as the node's other
// loopback test does (CONN_TEST_ALLOW_TCP=1 says the machine is isolated). setup/node/test.sh leaves this file out (NEVER_RUN).
const skip = process.env.CONN_TEST_ALLOW_TCP === '1' || readMachine().tier !== 'shared' ? false : 'this machine is shared, and a shared machine opens no TCP listener, not even for a test';

const ALIAS = '/Users/someone-else-' + crypto.randomBytes(3).toString('hex');   // a spelling no folder of this machine has
const idOf = (real) => crypto.createHash('sha1').update(real).digest('hex').slice(0, 10);

async function start({ homeAliases }) {
  const base = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'node-alias-')));
  const home = path.join(base, 'home');
  const repo = path.join(base, 'repo');
  const outDir = path.join(repo, 'setup', 'transcript-reader', 'out');
  fs.mkdirSync(path.join(home, 'work', 'plan'), { recursive: true });
  fs.mkdirSync(path.join(home, '.ssh'), { recursive: true });
  fs.mkdirSync(outDir, { recursive: true });
  fs.writeFileSync(path.join(home, 'work', 'plan', 'PLAN.md'), '# Plan\n');
  fs.writeFileSync(path.join(home, 'work', 'plan', 'sketch.html'), '<!doctype html><title>s</title>');
  fs.writeFileSync(path.join(home, '.ssh', 'notes.md'), '# hidden\n');
  fs.writeFileSync(path.join(outDir, 'prototype.html'), '<!doctype html><head><meta name="reader-token" content="__READER_TOKEN__"></head>');
  let api;
  const server = http.createServer((req, res) => { if (!api.handle(req, res)) { res.writeHead(404); res.end('not here'); } });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const port = server.address().port;
  api = create({ root: repo, port, outDir, homeDir: home, tempRoots: [path.join(base, 'temp')], homeAliases, claudeSessionsDir: path.join(base, 'sessions'), pinsFile: path.join(base, 'pins.json'), folderPinsFile: path.join(base, 'folder-pins.json') });
  const host = 'localhost:' + port;
  const request = ({ method = 'GET', path: target, headers = {}, body }) => new Promise((resolve, reject) => {
    const payload = body === undefined ? undefined : JSON.stringify(body);
    const req = http.request({ agent: false, host: '127.0.0.1', port, method, path: target, headers: { Host: host, ...headers, ...(payload !== undefined ? { 'Content-Length': Buffer.byteLength(payload) } : {}) } }, (res) => {
      let raw = '';
      res.setEncoding('utf8');
      res.on('data', (chunk) => { raw += chunk; });
      res.on('end', () => { let json = null; try { json = JSON.parse(raw); } catch { /* not json */ } resolve({ status: res.statusCode, raw, json }); });
    });
    req.on('error', reject);
    if (payload !== undefined) req.write(payload);
    req.end();
  });
  const page = await request({ path: '/setup/transcript-reader/out/prototype.html', headers: { 'Sec-Fetch-Site': 'none', 'Sec-Fetch-Mode': 'navigate', 'Sec-Fetch-Dest': 'document' } });
  const token = page.raw.match(/content="([0-9a-f]{64})"/)[1];
  const post = (command, body) => request({ method: 'POST', path: '/api/transcript-reader/' + command, headers: { Origin: 'http://' + host, 'Content-Type': 'application/json', [TOKEN_HEADER]: token, 'Sec-Fetch-Site': 'same-origin' }, body });
  const get = (command) => request({ path: '/api/transcript-reader/' + command, headers: { [TOKEN_HEADER]: token, 'Sec-Fetch-Site': 'same-origin' } });
  return { home, outDir, post, get, close: () => new Promise((resolve) => server.close(() => { api.close(); resolve(); })) };
}

test('on a node, a folder named under the other spelling of the home is the same folder, with the same answer', { skip }, async (t) => {
  const lab = await start({ homeAliases: [ALIAS] });
  t.after(lab.close);
  const real = await lab.post('dir-list', { path: path.join(lab.home, 'work', 'plan') });
  const aliased = await lab.post('dir-list', { path: ALIAS + '/work/plan' });
  assert.equal(aliased.status, 200, aliased.raw);
  assert.deepEqual(aliased.json, real.json, 'one folder, one answer, whichever spelling asked');
  assert.equal(aliased.json.shown, '~/work/plan');
  assert.equal(aliased.json.path, path.join(lab.home, 'work', 'plan'), 'the answer names the real path, so a pin or a link made from it is one thing');
  assert.equal((await lab.post('dir-list', { path: ALIAS })).json.shown, '~', 'the home itself');
  const opened = await lab.post('dir-open', { path: ALIAS + '/work/plan/PLAN.md' });
  assert.equal(opened.status, 200, opened.raw);
  assert.equal(opened.json.dir, '~/work/plan');
});

test('a file a build lists under the other spelling opens, and a pin made under either spelling is one pin', { skip }, async (t) => {
  const lab = await start({ homeAliases: [ALIAS] });
  t.after(lab.close);
  const id = idOf(ALIAS + '/work/plan/sketch.html');
  fs.writeFileSync(path.join(lab.outDir, 'html-files.json'), JSON.stringify({ [id]: ALIAS + '/work/plan/sketch.html' }));
  const open = await lab.post('html-open', { id });
  assert.equal(open.status, 200, open.raw);
  assert.equal(open.json.name, 'sketch.html');
  const first = await lab.post('folder-pins', { op: 'add', path: ALIAS + '/work/plan' });
  assert.equal(first.status, 200, first.raw);
  await lab.post('folder-pins', { op: 'add', path: path.join(lab.home, 'work', 'plan') });
  const pins = (await lab.get('folder-pins')).json.pins;
  assert.equal(pins.length, 1);
  assert.equal(pins[0].path, path.join(lab.home, 'work', 'plan'));
});

test('the spelling does not lift any other rule: secret kinds stay shut, and another home or a path that climbs out is gone, never a same-named file here', { skip }, async (t) => {
  const lab = await start({ homeAliases: [ALIAS] });
  t.after(lab.close);
  const secret = await lab.post('dir-open', { path: ALIAS + '/.ssh/notes.md' });
  assert.equal(secret.status, 200);
  assert.deepEqual([secret.json.kind, secret.json.why], ['note', 'secret'], 'chosen as a note, and never read: the spelling does not make ~/.ssh any less secret');
  const other = await lab.post('dir-list', { path: '/Users/another-person-' + crypto.randomBytes(3).toString('hex') + '/work/plan' });
  assert.equal(other.status, 404);
  assert.equal(other.json.code, 'gone');
  const climbs = await lab.post('dir-list', { path: ALIAS + '/../../etc' });
  assert.notEqual(climbs.status, 200, 'a path that leaves the home through the alias is refused');
});

test('with no alias listed (the owner\'s Mac) the same spelling is just a path this machine does not have', { skip }, async (t) => {
  const lab = await start({ homeAliases: [] });
  t.after(lab.close);
  const gone = await lab.post('dir-list', { path: ALIAS + '/work/plan' });
  assert.equal(gone.status, 404);
  assert.equal(gone.json.code, 'gone');
  assert.equal((await lab.post('dir-list', { path: path.join(lab.home, 'work', 'plan') })).status, 200);
});
