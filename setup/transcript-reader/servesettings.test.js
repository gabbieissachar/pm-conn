'use strict';

// Tests for the settings serve.sh keeps between starts (out/serve-settings-<port>.conf): a plain restart, by anyone,
// brings the reader back with the same switches; an explicit off turns one off; --fresh ignores the kept file.
// Run from the repo root: node --test setup/transcript-reader/servesettings.test.js
// Each test starts a real reader server (serve.sh start) on a free port with a temporary settings file and stops it
// at the end. Only switches that do nothing at start are used (never CONN_READER_BOARD, which reads a Firstmate home),
// and the Tailscale address is requested only where it is not served (the kept request is what is checked).

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const net = require('net');
const os = require('os');
const path = require('path');
const { spawn, spawnSync } = require('child_process');

const SERVE = path.join(__dirname, 'serve.sh');
// These tests start a server as a private machine's, on loopback TCP. With no machine file of their own, serve.sh on a shared machine would take the node's real socket and meet the live node,
// so they name the private machine file the node's tests keep for the purpose (setup/node/test.sh gives the same one).
process.env.CONN_MACHINE_FILE = path.join(__dirname, '..', 'node', 'test-machine.json');
const REPO = path.resolve(__dirname, '..', '..');
const HAVE_TOOLS = ['lsof', 'curl', 'ps'].every((t) => spawnSync('which', [t]).status === 0);
const skip = HAVE_TOOLS ? false : 'needs lsof, curl and ps';

// Each call starts or stops a real server through serve.sh, which asks lsof and curl about it: 1 to 3 s on an idle machine, up to 40 s per test with 32 busy loops beside the suite, and a call
// that ran past the 60 s it was given ended its test ('' for the answer). What these tests check is what serve.sh keeps and does, not how fast a machine runs it, so the limit on a call only ends a
// hang (a call that never returns).
const SERVE_CALL_MS = 120000;

const freePort = () => new Promise((resolve) => { const s = net.createServer().listen(0, '127.0.0.1', () => { const { port } = s.address(); s.close(() => resolve(port)); }); });

// A lab: a port, a settings file, and a runner for serve.sh with a clean CONN_READER_* environment.
async function lab(t) {
  const port = await freePort();
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'reader-serve-settings-'));
  const file = path.join(dir, 'kept.conf');
  const run = (args, env = {}) => {
    const clean = {};
    for (const [k, v] of Object.entries(process.env)) if (!k.startsWith('CONN_READER_')) clean[k] = v;
    const r = spawnSync('bash', [SERVE, ...args, '--port', String(port)], { env: { ...clean, CONN_READER_CONN_ROUTE: '0', CONN_READER_SETTINGS_FILE: file, ...env }, encoding: 'utf8', timeout: SERVE_CALL_MS });
    return { out: r.stdout + r.stderr, code: r.status };
  };
  t.after(() => { run(['stop']); });
  const kept = () => Object.fromEntries(fs.readFileSync(file, 'utf8').split('\n').filter((l) => l.includes('=') && !l.startsWith('#')).map((l) => [l.slice(0, l.indexOf('=')), l.slice(l.indexOf('=') + 1)]));
  return { port, dir, file, run, kept };
}

const onLine = (status) => (status.match(/Switches on in the running reader: (.*)\./) || [])[1];

test('a start keeps its switches, a plain restart brings them back, status shows them', { skip }, async (t) => {
  const L = await lab(t);
  const first = L.run(['start'], { CONN_READER_BOARD_SEND: '1', CONN_READER_BOARD_REVIEW: 'on', CONN_READER_FLEET_TIMELINE: '1' });
  assert.match(first.out, /Reader server started/);
  assert.equal(L.kept().CONN_READER_BOARD_SEND, '1');
  assert.equal(L.kept().CONN_READER_BOARD_REVIEW, '1', 'on is kept as 1');
  assert.equal(L.kept().CONN_READER_BOARD_MARKS, '0');
  assert.equal(fs.statSync(L.file).mode & 0o777, 0o600, 'the kept file is the owner\'s alone');
  assert.equal(onLine(L.run(['status']).out), 'BOARD_SEND BOARD_REVIEW FLEET_TIMELINE');
  // restart with no flags and none of the variables: the same switches come back
  const again = L.run(['restart']);
  assert.match(again.out, /Reader server started/);
  const status = L.run(['status']).out;
  assert.equal(onLine(status), 'BOARD_SEND BOARD_REVIEW FLEET_TIMELINE');
  assert.match(status, /Kept for the next start or restart: BOARD_SEND BOARD_REVIEW FLEET_TIMELINE/);
  assert.doesNotMatch(status, /differ/);
});

test('an explicit off turns one switch off and leaves the others', { skip }, async (t) => {
  const L = await lab(t);
  L.run(['start'], { CONN_READER_BOARD_SEND: '1', CONN_READER_BOARD_MARKS: '1' });
  L.run(['restart'], { CONN_READER_BOARD_SEND: '0' });
  assert.equal(onLine(L.run(['status']).out), 'BOARD_MARKS');
  assert.equal(L.kept().CONN_READER_BOARD_SEND, '0', 'the off is kept too');
  L.run(['restart']);
  assert.equal(onLine(L.run(['status']).out), 'BOARD_MARKS', 'and stays off on the next plain restart');
});

test('the live page at the old address and the build without the embedded page are switches a restart keeps (S4a), both off unless asked for', { skip }, async (t) => {
  const L = await lab(t);
  const first = L.run(['start'], { CONN_READER_LIVE_ALIAS: 'on', CONN_READER_SKIP_EMBEDDED_PAGE: '1' });
  assert.match(first.out, /Reader server started/);
  assert.equal(L.kept().CONN_READER_LIVE_ALIAS, '1');
  assert.equal(L.kept().CONN_READER_SKIP_EMBEDDED_PAGE, '1');
  assert.equal(onLine(L.run(['status']).out), 'LIVE_ALIAS SKIP_EMBEDDED_PAGE');
  L.run(['restart']);
  assert.equal(onLine(L.run(['status']).out), 'LIVE_ALIAS SKIP_EMBEDDED_PAGE', 'a plain restart brings them back');
  L.run(['restart'], { CONN_READER_SKIP_EMBEDDED_PAGE: '0' });
  assert.equal(onLine(L.run(['status']).out), 'LIVE_ALIAS', 'the build switch off, the alias kept');
  assert.equal(L.kept().CONN_READER_SKIP_EMBEDDED_PAGE, '0');
  const plain = await lab(t);
  plain.run(['start']);
  assert.equal(plain.kept().CONN_READER_LIVE_ALIAS, '0', 'off unless asked for');
  assert.equal(plain.kept().CONN_READER_SKIP_EMBEDDED_PAGE, '0');
});

test('the phone\'s limits are kept settings: CONN_READER_PHONE_READONLY is a switch, CONN_READER_PHONE_ROOTS a list of folders ("default" clears it), and a plain restart brings both back', { skip }, async (t) => {
  const L = await lab(t);
  const first = L.run(['start'], { CONN_READER_PHONE_READONLY: '1', CONN_READER_PHONE_ROOTS: '@default:/tmp/phone-extra' });
  assert.match(first.out, /Reader server started/);
  assert.equal(L.kept().CONN_READER_PHONE_READONLY, '1');
  assert.equal(L.kept().CONN_READER_PHONE_ROOTS, '@default:/tmp/phone-extra');
  assert.equal(onLine(L.run(['status']).out), 'PHONE_READONLY PHONE_ROOTS', 'the running reader has both in its environment');
  L.run(['restart']);
  assert.equal(onLine(L.run(['status']).out), 'PHONE_READONLY PHONE_ROOTS', 'a plain restart brings them back');
  assert.equal(L.kept().CONN_READER_PHONE_ROOTS, '@default:/tmp/phone-extra');
  L.run(['restart'], { CONN_READER_PHONE_READONLY: '0' });
  assert.equal(onLine(L.run(['status']).out), 'PHONE_ROOTS', 'read only off by an explicit 0, the folders kept');
  assert.equal(L.kept().CONN_READER_PHONE_READONLY, '0');
  L.run(['restart'], { CONN_READER_PHONE_ROOTS: '~/workspace' });
  assert.equal(L.kept().CONN_READER_PHONE_ROOTS, '~/workspace', 'another list replaces the kept one');
  L.run(['restart'], { CONN_READER_PHONE_ROOTS: 'default' });
  assert.equal(L.kept().CONN_READER_PHONE_ROOTS, '', 'the word default clears it: the phone is not narrowed');
  assert.equal(onLine(L.run(['status']).out), 'none');
  L.run(['restart']);
  assert.equal(L.kept().CONN_READER_PHONE_ROOTS, '', 'and stays cleared');
  // Off unless asked for.
  const plain = await lab(t);
  plain.run(['start']);
  assert.equal(plain.kept().CONN_READER_PHONE_READONLY, '0');
  assert.equal(plain.kept().CONN_READER_PHONE_ROOTS, '');
});

test('--fresh ignores the kept file for one start, and that start is then what is kept', { skip }, async (t) => {
  const L = await lab(t);
  L.run(['start'], { CONN_READER_BOARD_SEND: '1' });
  L.run(['restart', '--fresh'], { CONN_READER_BOARD_MARKS: '1' });
  assert.equal(onLine(L.run(['status']).out), 'BOARD_MARKS');
  assert.equal(L.kept().CONN_READER_BOARD_SEND, '0');
});

test('the tailnet request is kept, and --no-tailnet turns it off', { skip }, async (t) => {
  const L = await lab(t);
  // No passcode file in this lab: the address is not served, but the request is what restarts must remember.
  const noPass = path.join(L.dir, 'no-passcode.json');
  L.run(['start', '--tailnet-https', '--https-port', '48443'], { CONN_READER_PASSCODE_FILE: noPass });
  assert.equal(L.kept().CONN_READER_TAILNET, '1');
  assert.equal(L.kept().CONN_READER_TAILNET_HTTPS, '1');
  assert.equal(L.kept().CONN_READER_HTTPS_PORT, '48443');
  L.run(['restart'], { CONN_READER_PASSCODE_FILE: noPass });
  assert.equal(L.kept().CONN_READER_TAILNET_HTTPS, '1', 'a plain restart keeps it');
  assert.equal(L.kept().CONN_READER_HTTPS_PORT, '48443');
  L.run(['restart', '--no-tailnet-https'], { CONN_READER_PASSCODE_FILE: noPass });
  assert.equal(L.kept().CONN_READER_TAILNET, '1');
  assert.equal(L.kept().CONN_READER_TAILNET_HTTPS, '0');
  L.run(['restart', '--no-tailnet'], { CONN_READER_PASSCODE_FILE: noPass });
  assert.equal(L.kept().CONN_READER_TAILNET, '0');
  assert.equal(L.kept().CONN_READER_TAILNET_HTTPS, '0');
});

test('the store recorder path is kept, off by the word off, and dropped with a note when the file is gone', { skip }, async (t) => {
  const L = await lab(t);
  const recorder = path.join(L.dir, 'recorder.py');
  fs.writeFileSync(recorder, '# a stand-in\n');
  L.run(['start'], { CONN_READER_STORE_RECORDER: recorder });
  assert.equal(L.kept().CONN_READER_STORE_RECORDER, recorder);
  L.run(['restart']);
  assert.equal(onLine(L.run(['status']).out), 'STORE_RECORDER');
  L.run(['restart'], { CONN_READER_STORE_RECORDER: 'off' });
  assert.equal(L.kept().CONN_READER_STORE_RECORDER, '');
  L.run(['restart'], { CONN_READER_STORE_RECORDER: recorder });
  fs.renameSync(recorder, recorder + '.gone');
  const gone = L.run(['restart']);
  assert.match(gone.out, /kept store recorder .* no longer exists/);
  assert.equal(L.kept().CONN_READER_STORE_RECORDER, '');
});

test('the first restart of a reader started by hand takes over its switches', { skip }, async (t) => {
  const L = await lab(t);
  // As the owner's live reader was: started with node and the switches in its environment, no kept file.
  const clean = {};
  for (const [k, v] of Object.entries(process.env)) if (!k.startsWith('CONN_READER_')) clean[k] = v;
  const child = spawn('node', [path.join(__dirname, 'server.js'), '--port', String(L.port), '--root', REPO], { env: { ...clean, CONN_READER_CONN_ROUTE: '0', CONN_READER_BOARD_MARKS: '1', CONN_READER_BOARD_REVIEW: '1' }, stdio: 'ignore', detached: true });
  child.unref();
  for (let i = 0; i < 40 && !/serves this copy/.test(L.run(['status']).out); i++) await new Promise((r) => setTimeout(r, 250));
  const before = L.run(['status']);
  assert.equal(onLine(before.out), 'BOARD_MARKS BOARD_REVIEW');
  assert.match(before.out, /Nothing kept yet/);
  const restart = L.run(['restart']);
  assert.match(restart.out, /Kept the running reader's settings/);
  assert.equal(onLine(L.run(['status']).out), 'BOARD_MARKS BOARD_REVIEW', 'the restart did not drop them');
  assert.equal(L.kept().CONN_READER_BOARD_MARKS, '1');
});

test('status says when the running reader differs from the kept settings', { skip }, async (t) => {
  const L = await lab(t);
  L.run(['start'], { CONN_READER_BOARD_SEND: '1' });
  fs.writeFileSync(L.file, fs.readFileSync(L.file, 'utf8').replace('CONN_READER_BOARD_MARKS=0', 'CONN_READER_BOARD_MARKS=1'));
  assert.match(L.run(['status']).out, /differ from the kept ones; restart to apply/);
});

test('a file with unknown keys or odd lines is read safely (nothing is evaluated)', { skip }, async (t) => {
  const L = await lab(t);
  const marker = path.join(L.dir, 'evaluated');
  fs.writeFileSync(L.file, `# comment\nEVIL=$(touch ${marker})\nCONN_READER_BOARD_SEND=$(touch ${marker})\nnot a setting\nCONN_READER_BOARD_MARKS=1\n`);
  const r = L.run(['start']);
  assert.match(r.out, /Reader server started/);
  assert.equal(fs.existsSync(marker), false);
  assert.equal(onLine(L.run(['status']).out), 'BOARD_MARKS');
});
