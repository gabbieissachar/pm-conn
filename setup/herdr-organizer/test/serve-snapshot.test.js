'use strict';

// The organizer server's snapshot route, end to end: the real setup/organizer-serve.sh on a free port (never 8767), with
// a stand-in `herdr` first on PATH. POST /api/herdr-workspace-organizer/snapshot runs the snapshot tool, so it must answer
// only the organizer page itself (the same guard as the other routes) and must share one run among the requests that
// arrive while it runs.
//
// The tool writes its result beside its own script, so the script runs in a scratch root: symlinks to the real script
// and the real server code, and a copy of the tool's Python files (state folder included). Nothing under the repository
// is written, and nothing reaches a real Herdr: the stand-in `herdr` logs each call and answers it with the node's stand-in
// (setup/node/fake-herdr.js, which a node's copy holds; the browser gates' e2e/ is not part of it). A run is counted by the stand-in's log, never by timing.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const http = require('http');
const net = require('net');
const os = require('os');
const path = require('path');
const { execFileSync } = require('child_process');
const { tempTree } = require('./helpers');

const REPO = path.join(__dirname, '..', '..', '..');
const TOOL_FOLDER = path.join(REPO, 'setup', 'herdr');
const FAKE_HERDR = path.join(REPO, 'setup', 'node', 'fake-herdr.js');
const SNAPSHOT = '/api/herdr-workspace-organizer/snapshot';
const TOKEN_ROUTE = '/api/herdr-organizer/token';
// How long the stand-in takes to answer `api snapshot`: wide enough that every request of a burst arrives while the first run is still going.
const RUN_SECONDS = '1';

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const freePort = () => new Promise((resolve) => { const s = net.createServer().listen(0, '127.0.0.1', () => { const { port } = s.address(); s.close(() => resolve(port)); }); });
const listenerPids = (port) => { try { return execFileSync('lsof', ['-tiTCP:' + port, '-sTCP:LISTEN'], { encoding: 'utf8' }).split('\n').filter(Boolean).map(Number); } catch { return []; } };

function missingTool() {
  if (process.platform === 'win32') return 'the serve script needs a Unix shell';
  for (const tool of ['lsof', 'curl', 'python3', 'bash', 'ps']) {
    try { execFileSync('sh', ['-c', 'command -v "$1"', 'sh', tool], { stdio: 'ignore' }); } catch { return `the serve script needs ${tool}`; }
  }
  return false;
}

// One request to the lab server, with every header set by hand (a browser's Host, Origin and Fetch-Metadata are what the guard reads).
function request(port, { method = 'GET', target, headers = {}, body } = {}) {
  return new Promise((resolve, reject) => {
    const payload = body === undefined ? undefined : Buffer.from(body);
    const req = http.request({
      host: '127.0.0.1', port, method, path: target, agent: false,
      headers: { Host: `localhost:${port}`, ...headers, ...(payload ? { 'Content-Length': payload.length } : {}) },
    }, (res) => {
      let raw = '';
      res.setEncoding('utf8');
      res.on('data', (chunk) => { raw += chunk; });
      res.on('end', () => { let parsed = null; try { parsed = JSON.parse(raw); } catch { /* not JSON */ } resolve({ status: res.statusCode, raw, json: parsed }); });
    });
    req.on('error', reject);
    if (payload) req.write(payload);
    req.end();
  });
}

// The scratch root, the stand-in Herdr, and the real serve script started on a free port. Resolves to the lab and what to ask of it.
async function startLab(t) {
  const tree = tempTree('organizer-snapshot-');
  const root = tree.mkdir('repo');
  tree.link('repo/setup/organizer-serve.sh', path.join(REPO, 'setup', 'organizer-serve.sh'));
  tree.link('repo/setup/tailnet-lib.sh', path.join(REPO, 'setup', 'tailnet-lib.sh'));
  tree.link('repo/setup/herdr-organizer', path.join(REPO, 'setup', 'herdr-organizer'));
  tree.link('repo/setup/node', path.join(REPO, 'setup', 'node'));
  for (const name of fs.readdirSync(TOOL_FOLDER)) {
    if (name.endsWith('.py') && !name.startsWith('test-')) tree.write('repo/setup/herdr/' + name, fs.readFileSync(path.join(TOOL_FOLDER, name)));
  }
  const callsFile = tree.write('calls.log', '');
  tree.write('serve.log', '');
  const shim = tree.write('bin/herdr', [
    '#!/bin/sh',
    `echo "$*" >> '${callsFile}'`,
    `case "$*" in *"api snapshot"*) sleep ${RUN_SECONDS};; esac`,
    `exec '${process.execPath}' '${FAKE_HERDR}' "$@"`,
    '',
  ].join('\n'));
  fs.chmodSync(shim, 0o755);
  const home = tree.mkdir('home');
  // A scrubbed environment: none of the shell's HERDR_*, FM_*, CLAUDE* or CONN_* values reach the server or the tool.
  const env = {
    PATH: tree.abs('bin') + path.delimiter + process.env.PATH,
    HOME: home, CODEX_HOME: path.join(home, '.codex'), CLAUDE_CONFIG_DIR: path.join(home, '.claude'), XDG_CONFIG_HOME: path.join(home, '.config'),
    PYTHONDONTWRITEBYTECODE: '1', CONN_ORGANIZER_LOG: tree.abs('serve.log'),
    // The suite starts the organizer as a private machine's, on loopback TCP. Without a machine file of its own, the script on a shared machine would take the node's real socket and meet the live node.
    CONN_MACHINE_FILE: path.join(REPO, 'setup', 'node', 'test-machine.json'),
  };
  // The script takes the git repository around it as its root, so a scratch root inside one (a TMPDIR in a checkout) would run the tool there.
  let insideRepository = true;
  try { execFileSync('git', ['-C', root, 'rev-parse', '--show-toplevel'], { stdio: 'ignore' }); } catch { insideRepository = false; }
  const port = await freePort();
  // Whatever listens on the lab port and was started from this scratch root is stopped, also a server the script's 1 s start check gave up on (it leaves it running).
  const ours = (pid) => { try { return execFileSync('ps', ['-o', 'command=', '-p', String(pid)], { encoding: 'utf8' }).includes(tree.root); } catch { return false; } };
  t.after(async () => {
    for (const pid of listenerPids(port).filter(ours)) { try { process.kill(pid); } catch { /* already gone */ } }
    await sleep(300);
    tree.sweep('repo/setup/herdr/state/workspace-organizer');
    tree.trackDir('repo/setup/herdr/state/workspace-organizer');
    tree.trackDir('repo/setup/herdr/state');
    tree.cleanup();
  });
  assert.equal(insideRepository, false, 'the scratch root is inside a git repository (TMPDIR ' + os.tmpdir() + '): the script would use that repository as its root');
  const output = execFileSync('bash', [path.join(root, 'setup', 'organizer-serve.sh'), '--port', String(port), '--no-tailnet'], { cwd: root, env, encoding: 'utf8', timeout: 30000 });
  assert.match(output, /Organizer server started at http:\/\/localhost:/);

  const calls = () => fs.readFileSync(callsFile, 'utf8').split('\n').filter(Boolean);
  // A run of the tool is two Herdr calls (the session list, then the snapshot); count the snapshots.
  const runs = () => {
    const all = calls();
    const snapshots = all.filter((line) => line.includes('api snapshot')).length;
    assert.equal(all.length, snapshots * 2, 'each run of the tool makes two Herdr calls: ' + all.join(' | '));
    return snapshots;
  };
  return { port, root, origin: `http://localhost:${port}`, request: (options) => request(port, options), calls, runs, snapshotFile: path.join(root, 'setup', 'herdr', 'state', 'workspace-organizer', 'live-snapshot.json') };
}

// The page's own way in: it fetches the token, then posts a JSON body with the token header (apps/wip-herdr-workspace-organizer.html, refreshSnapshot).
async function pageToken(lab) {
  const response = await lab.request({ target: TOKEN_ROUTE, headers: { 'Sec-Fetch-Site': 'same-origin' } });
  assert.equal(response.status, 200);
  return { header: response.json.header, token: response.json.token };
}

// The page's own request (token, then a JSON body with the token header) is what pageRequest sends below; phone.test.js
// ("the page's Refresh snapshot sends the token and a JSON body") keeps the page in that shape.
test('organizer-serve.sh: the snapshot route answers only the organizer page, and a burst shares one run', { skip: missingTool() }, async (t) => {
  const lab = await startLab(t);
  const { header, token } = await pageToken(lab);
  const foreign = `http://localhost:${lab.port + 1}`;
  const json = { 'Content-Type': 'application/json', [header]: token };
  const post = (headers, body = '{}') => lab.request({ method: 'POST', target: SNAPSHOT, headers, body });
  const pageRequest = () => post({ Origin: lab.origin, 'Sec-Fetch-Site': 'same-origin', ...json });

  await t.test('a request from anywhere but the page is refused and starts no run', async () => {
    const before = lab.runs();
    const refusals = [
      ['a page on another localhost port, JSON, a valid token', 403, { Origin: foreign, 'Sec-Fetch-Site': 'same-site', ...json }],
      ['a page on another localhost port, a simple text/plain post, no token', 403, { Origin: foreign, 'Sec-Fetch-Site': 'same-site', 'Content-Type': 'text/plain' }],
      ['another site, a valid token', 403, { Origin: 'http://evil.example', 'Sec-Fetch-Site': 'cross-site', ...json }],
      ['no Origin (a no-cors send), a valid token', 403, { 'Sec-Fetch-Site': 'same-site', ...json }],
      ['a browser without Fetch-Metadata, a foreign Origin, a valid token', 403, { Origin: foreign, ...json }],
      ['DNS rebinding: a Host the server does not serve, its own Origin, a valid token', 403, { Host: `evil.example:${lab.port}`, Origin: `http://evil.example:${lab.port}`, 'Sec-Fetch-Site': 'same-origin', ...json }],
      ['the right origin and token, text/plain', 415, { Origin: lab.origin, 'Sec-Fetch-Site': 'same-origin', 'Content-Type': 'text/plain', [header]: token }],
      ['the right origin and token, no content type', 415, { Origin: lab.origin, 'Sec-Fetch-Site': 'same-origin', [header]: token }],
      ['the right origin, JSON, no token', 403, { Origin: lab.origin, 'Sec-Fetch-Site': 'same-origin', 'Content-Type': 'application/json' }],
      ['the right origin, JSON, a wrong token', 403, { Origin: lab.origin, 'Sec-Fetch-Site': 'same-origin', 'Content-Type': 'application/json', [header]: 'not-the-token' }],
    ];
    for (const [name, status, headers] of refusals) {
      const response = await post(headers);
      assert.equal(response.status, status, name + ': ' + response.raw);
      assert.equal(response.json && response.json.status, 'error', name);
      assert.equal(response.json && response.json.code, 'refused', name);
    }
    assert.equal((await lab.request({ target: SNAPSHOT, headers: { Origin: foreign, 'Sec-Fetch-Site': 'same-site' } })).status, 405, 'a GET is still told to POST');
    assert.equal(lab.runs() - before, 0, 'no refused request may run the tool');
  });

  await t.test('a burst of foreign posts starts no run', async () => {
    const before = lab.runs();
    const results = await Promise.all(Array.from({ length: 40 }, () => post({ Origin: foreign, 'Sec-Fetch-Site': 'same-site', 'Content-Type': 'text/plain' }, '')));
    assert.deepEqual(results.map((response) => response.status), Array(40).fill(403));
    assert.equal(lab.runs() - before, 0);
  });

  await t.test("the page's own request runs the tool once and answers 200", async () => {
    const before = lab.runs();
    const response = await pageRequest();
    assert.equal(response.status, 200, response.raw);
    assert.equal(response.json.status, 'ok');
    assert.match(response.json.output, /Wrote .*live-snapshot\.json/);
    assert.ok(response.json.output.includes(lab.root), 'the snapshot was written in the scratch root');
    assert.ok(fs.existsSync(lab.snapshotFile), 'the live snapshot file is in the scratch root');
    assert.equal(lab.runs() - before, 1);
  });

  await t.test('a burst of the same request shares one run', async () => {
    const before = lab.runs();
    const results = await Promise.all(Array.from({ length: 20 }, () => pageRequest()));
    assert.deepEqual(results.map((response) => response.status), Array(20).fill(200));
    assert.equal(new Set(results.map((response) => response.raw)).size, 1, 'every waiter gets the shared answer');
    assert.equal(lab.runs() - before, 1, 'one run for the whole burst');
  });

  await t.test('the shared run is cleared when it settles: the next request runs again', async () => {
    const before = lab.runs();
    assert.equal((await pageRequest()).status, 200);
    assert.equal(lab.runs() - before, 1);
  });
});
