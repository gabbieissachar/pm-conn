'use strict';

// The browser's script policy for the organizer page (page-policy.js): the page's one inline script is named by its hash, so no other script runs in it.

const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const http = require('node:http');
const net = require('node:net');
const path = require('node:path');
const { execFileSync } = require('node:child_process');
const { contentSecurityPolicy, pageHeaders, inlineScripts, BASE } = require('../page-policy');
const { tempTree } = require('./helpers');

const REPO = path.join(__dirname, '..', '..', '..');
const PAGE = path.join(REPO, 'apps', 'wip-herdr-workspace-organizer.html');
const html = fs.readFileSync(PAGE, 'utf8');
const hashOf = (text) => 'sha256-' + crypto.createHash('sha256').update(text, 'utf8').digest('base64');

test('the page is the page the policy was written for: one inline script with no attributes, so the policy names it instead of falling back', () => {
  const scripts = inlineScripts(html);
  assert.equal(scripts.length, 1, 'a second script would make the policy fall back to the older one');
  assert.equal(scripts[0].attributes, '');
  assert.match(contentSecurityPolicy(html), /; script-src 'sha256-[A-Za-z0-9+/]+=*'$/);
});

test('the policy names the page\'s own script by its hash and keeps the older rules', () => {
  const policy = contentSecurityPolicy(html);
  assert.equal(policy, `${BASE}; object-src 'none'; script-src '${hashOf(inlineScripts(html)[0].text)}'`);
  assert.match(policy, /frame-ancestors 'none'/);
  assert.match(policy, /base-uri 'none'/);
  assert.equal(contentSecurityPolicy(Buffer.from(html)), policy, 'a Buffer is the same page');
  // another script text is another hash: an edit of the page is followed at the next load, an injected script is not named
  assert.notEqual(contentSecurityPolicy(html.replace('const COMPACT_KEY', 'const COMPACT_KEY_2')), policy);
  const headers = pageHeaders(html);
  assert.equal(headers['X-Frame-Options'], 'DENY');
  assert.equal(headers['Cache-Control'], 'no-store');
  assert.equal(Object.keys(headers).some((name) => /^access-control-/i.test(name)), false);
});

test('a page with another number of scripts, or a script with attributes, falls back to the older policy instead of one that would stop it', () => {
  assert.equal(contentSecurityPolicy('<p>none</p>'), BASE);
  assert.equal(contentSecurityPolicy('<script>a()</script><script>b()</script>'), BASE);
  assert.equal(contentSecurityPolicy('<script type="module">a()</script>'), BASE);
  assert.equal(contentSecurityPolicy('<script src="x.js"></script>'), BASE);
  assert.match(contentSecurityPolicy('<script>a()</script>'), /script-src 'sha256-/);
});

test('organizer-serve.sh sends the policy with the page it serves, and the hash is that page\'s', async (t) => {
  const tree = tempTree('herdr-policy-serve-');
  const free = () => new Promise((resolve) => { const s = net.createServer().listen(0, '127.0.0.1', () => { const { port } = s.address(); s.close(() => resolve(port)); }); });
  const port = await free();
  tree.mkdir('home');
  tree.mkdir('tools/state/workspace-organizer');
  tree.mkdir('fm-home');
  const machineFile = tree.write('machine.json', JSON.stringify({ id: 'lab', label: 'Lab', tier: 'private' }));
  const env = {
    PATH: process.env.PATH, HOME: tree.abs('home'), HERDR_ORGANIZER_TOOL_ROOT: tree.abs('tools'), HERDR_ORGANIZER_FM_HOME: tree.abs('fm-home'),
    HERDR_ORGANIZER_ROLLOVER_HOMES: 'scratch=' + tree.abs('fm-home'), HERDR_ORGANIZER_GAUGE_SCRIPT: tree.abs('gauge.sh'),
    CONN_MACHINE_FILE: machineFile, CONN_LINKS_FILE: tree.abs('no-links.json'),
  };
  const run = (...args) => execFileSync('bash', [path.join(REPO, 'setup', 'organizer-serve.sh'), '--port', String(port), ...args], { cwd: REPO, env, encoding: 'utf8', timeout: 30000 });
  t.after(async () => {
    try { run('stop'); } catch { /* already stopped */ }
    await new Promise((resolve) => setTimeout(resolve, 300));
    tree.sweep('tools/state/workspace-organizer');
    for (const rel of ['tools/state/workspace-organizer', 'tools/state', 'tools', 'home', 'fm-home']) tree.trackDir(rel);
    tree.cleanup();
  });
  assert.match(run(), /Organizer server started/);
  const page = await new Promise((resolve, reject) => {
    http.get({ host: '127.0.0.1', port, path: '/apps/wip-herdr-workspace-organizer.html', headers: { Host: `localhost:${port}` } }, (res) => {
      const chunks = [];
      res.on('data', (chunk) => chunks.push(chunk));
      res.on('end', () => resolve({ status: res.statusCode, headers: res.headers, body: Buffer.concat(chunks).toString('utf8') }));
    }).on('error', reject);
  });
  assert.equal(page.status, 200);
  assert.equal(page.body, html);
  assert.equal(page.headers['content-security-policy'], contentSecurityPolicy(html));
  assert.match(page.headers['content-security-policy'], /script-src 'sha256-[A-Za-z0-9+/]+=*'/);
  assert.equal(page.headers['x-frame-options'], 'DENY');
  // this machine has no links: the machine list is this machine alone
  const token = await new Promise((resolve, reject) => {
    http.get({ host: '127.0.0.1', port, path: '/api/herdr-organizer/token', headers: { Host: `localhost:${port}` } }, (res) => { let raw = ''; res.setEncoding('utf8'); res.on('data', (c) => { raw += c; }); res.on('end', () => resolve(JSON.parse(raw).token)); }).on('error', reject);
  });
  const answer = await new Promise((resolve, reject) => {
    const body = JSON.stringify({ action: 'machines' });
    const req = http.request({ host: '127.0.0.1', port, method: 'POST', path: '/api/herdr-organizer/run', headers: { Host: `localhost:${port}`, Origin: `http://localhost:${port}`, 'Content-Type': 'application/json', 'Content-Length': Buffer.byteLength(body), 'X-Herdr-Organizer-Token': token } }, (res) => { let raw = ''; res.setEncoding('utf8'); res.on('data', (c) => { raw += c; }); res.on('end', () => resolve(JSON.parse(raw))); });
    req.on('error', reject);
    req.end(body);
  });
  assert.deepEqual(answer.data.self, { id: 'lab', label: 'Lab', tier: 'private' });
  assert.equal(answer.data.machines.length, 1);
});
