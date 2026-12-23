'use strict';

// node --test setup/node/unix-listen.test.js
// The owner-only unix socket both servers of a shared machine listen on (unix-listen.js). Everything runs in a folder made here under /tmp
// (a socket address holds at most about 100 bytes, which a long temp folder would not leave room for); nothing outside it is touched.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const http = require('http');
const os = require('os');
const path = require('path');
const { spawn } = require('child_process');
const { listenUnix, SocketError, MAX_PATH_BYTES } = require('./unix-listen');

const sandbox = () => fs.mkdtempSync(path.join('/tmp', 'cn-'));
const mode = (file) => fs.lstatSync(file).mode & 0o777;
const get = (socketPath) => new Promise((resolve, reject) => {
  http.get({ socketPath, path: '/', headers: { host: 'localhost:18768' } }, (res) => {
    let body = '';
    res.setEncoding('utf8');
    res.on('data', (chunk) => { body += chunk; });
    res.on('end', () => resolve({ status: res.statusCode, body }));
  }).on('error', reject);
});
const plainServer = () => http.createServer((req, res) => { res.end('hello ' + req.headers.host); });

test('the socket is owner-only (0600) in an owner-only folder (0700), and answers HTTP', async () => {
  const dir = path.join(sandbox(), 'run');
  const file = path.join(dir, 'reader.sock');
  const listener = await listenUnix(plainServer(), file);
  try {
    assert.equal(mode(dir), 0o700, 'a folder made for the socket is 0700');
    assert.equal(mode(file), 0o600);
    assert.ok(fs.lstatSync(file).isSocket());
    assert.equal(fs.lstatSync(file).uid, process.getuid());
    assert.deepEqual(await get(file), { status: 200, body: 'hello localhost:18768' });
  } finally { await listener.close(); }
  assert.equal(fs.existsSync(file), false, 'closing removes the socket');
});

test('a folder this account owns with looser permissions is tightened to 0700', async () => {
  const dir = path.join(sandbox(), 'run');
  fs.mkdirSync(dir, { mode: 0o755 });
  fs.chmodSync(dir, 0o755);
  const listener = await listenUnix(plainServer(), path.join(dir, 'o.sock'));
  try { assert.equal(mode(dir), 0o700); } finally { await listener.close(); }
});

test('a folder that is a link, a file that is not a folder, a folder of another account and a relative or long path are refused', async () => {
  const base = sandbox();
  const real = path.join(base, 'real');
  fs.mkdirSync(real, { mode: 0o700 });
  fs.symlinkSync(real, path.join(base, 'link'));
  await assert.rejects(listenUnix(plainServer(), path.join(base, 'link', 'a.sock')), /is a link/);
  fs.writeFileSync(path.join(base, 'plain'), 'x');
  await assert.rejects(listenUnix(plainServer(), path.join(base, 'plain', 'a.sock')), /cannot be read|is not a folder/);
  await assert.rejects(listenUnix(plainServer(), path.join(real, 'a.sock'), { uid: process.getuid() + 1 }), /belongs to another account/);
  await assert.rejects(listenUnix(plainServer(), 'a.sock'), /absolute path/);
  const long = path.join(base, 'x'.repeat(MAX_PATH_BYTES), 'a.sock');
  await assert.rejects(listenUnix(plainServer(), long), (error) => error instanceof SocketError && /longer than 100 bytes/.test(error.message));
});

test('a file that is not a socket is never replaced', async () => {
  const dir = path.join(sandbox(), 'run');
  fs.mkdirSync(dir, { mode: 0o700 });
  const file = path.join(dir, 'reader.sock');
  fs.writeFileSync(file, 'precious');
  await assert.rejects(listenUnix(plainServer(), file), /exists and is not a socket/);
  assert.equal(fs.readFileSync(file, 'utf8'), 'precious');
});

test('a socket a live server holds is refused, and the first server keeps answering', async () => {
  const dir = path.join(sandbox(), 'run');
  const file = path.join(dir, 'reader.sock');
  const first = await listenUnix(plainServer(), file);
  try {
    await assert.rejects(listenUnix(plainServer(), file), /already answers/);
    assert.equal((await get(file)).status, 200);
  } finally { await first.close(); }
});

test('a socket a crashed server left behind is removed and a new one is made', async () => {
  const dir = path.join(sandbox(), 'run');
  fs.mkdirSync(dir, { mode: 0o700 });
  const file = path.join(dir, 'reader.sock');
  const child = spawn(process.execPath, ['-e', `require('net').createServer().listen(${JSON.stringify(file)}, () => process.stdout.write('up\\n'))`], { stdio: ['ignore', 'pipe', 'inherit'] });
  await new Promise((resolve, reject) => { child.stdout.once('data', resolve); child.once('error', reject); });
  const exited = new Promise((resolve) => child.once('exit', resolve));
  child.kill('SIGKILL');
  await exited;
  assert.ok(fs.lstatSync(file).isSocket(), 'the crash left the socket file');
  const listener = await listenUnix(plainServer(), file);
  try { assert.equal((await get(file)).status, 200); assert.equal(mode(file), 0o600); } finally { await listener.close(); }
});

test('three starts in one process on one stale socket at once: exactly one wins, and it stays reachable', async () => {
  const dir = path.join(sandbox(), 'run');
  fs.mkdirSync(dir, { mode: 0o700 });
  const file = path.join(dir, 'reader.sock');
  const child = spawn(process.execPath, ['-e', `require('net').createServer().listen(${JSON.stringify(file)}, () => process.stdout.write('up\\n'))`], { stdio: ['ignore', 'pipe', 'inherit'] });
  await new Promise((resolve, reject) => { child.stdout.once('data', resolve); child.once('error', reject); });
  const exited = new Promise((resolve) => child.once('exit', resolve));
  child.kill('SIGKILL');
  await exited;
  const results = await Promise.allSettled([listenUnix(plainServer(), file), listenUnix(plainServer(), file), listenUnix(plainServer(), file)]);
  const won = results.filter((result) => result.status === 'fulfilled');
  try {
    assert.equal(won.length, 1, results.map((result) => result.status === 'fulfilled' ? 'won' : result.reason.message).join(' | '));
    for (const lost of results.filter((result) => result.status === 'rejected')) assert.match(lost.reason.message, /already answers|replaced while|Could not listen/);
    assert.equal((await get(file)).status, 200, 'the winner is the one that answers');
  } finally { for (const one of won) await one.value.close(); }
});

test('the process umask is back where it was after the bind', async () => {
  const before = process.umask();
  const listener = await listenUnix(plainServer(), path.join(sandbox(), 'run', 'a.sock'));
  try { assert.equal(process.umask(), before); } finally { await listener.close(); }
});

test('a server on a socket opens no TCP port', async () => {
  const server = plainServer();
  const listener = await listenUnix(server, path.join(sandbox(), 'run', 'a.sock'));
  try {
    assert.equal(typeof server.address(), 'string', 'a socket server\'s address is its path, not { address, port }');
    assert.ok(os.platform() !== 'win32');
  } finally { await listener.close(); }
});
