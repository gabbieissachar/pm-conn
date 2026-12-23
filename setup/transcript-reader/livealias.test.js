'use strict';

// The old address (out/prototype.html, the embedded page) sent to the lite page, behind a flag (S4a; README "The live page at the old address").
// Run from the repo root: node --test setup/transcript-reader/livealias.test.js
// A real server on a free port over a temporary out/ folder, Herdr and reader.py never reached; no real page, session or pane is read.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const net = require('net');
const http = require('http');
const os = require('os');
const path = require('path');
const { copyId, COPY_HEADER, TOKEN_META } = require('./api');
const { start } = require('./server');

const OLD = '/setup/transcript-reader/out/prototype.html';
const LIVE = '/setup/transcript-reader/out/live/index.html';
const NAVIGATE = { 'Sec-Fetch-Site': 'none', 'Sec-Fetch-Mode': 'navigate', 'Sec-Fetch-Dest': 'document' };

function repoCopy() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'reader-alias-'));
  const out = path.join(root, 'setup', 'transcript-reader', 'out');
  fs.mkdirSync(path.join(out, 'live'), { recursive: true });
  fs.writeFileSync(path.join(out, 'prototype.html'), `<!doctype html>${TOKEN_META}EMBEDDED`);
  fs.writeFileSync(path.join(out, 'questionnaire.html'), `<!doctype html>${TOKEN_META}SHEET`);
  fs.writeFileSync(path.join(out, 'live', 'index.html'), `<!doctype html>${TOKEN_META}<meta name="reader-turns" content="">LITE`);
  fs.writeFileSync(path.join(out, 'sessions.txt'), 'aaaaaaaa-1111-4111-8111-111111111111\n');
  return root;
}
const freePort = () => new Promise((resolve) => { const s = net.createServer().listen(0, '127.0.0.1', () => { const { port } = s.address(); s.close(() => resolve(port)); }); });
const get = (port, urlPath, headers = {}) => new Promise((resolve, reject) => {
  http.get({ host: '127.0.0.1', port, path: urlPath, headers: { Host: 'localhost:' + port, ...headers } }, (res) => {
    let raw = '';
    res.on('data', (chunk) => { raw += chunk; });
    res.on('end', () => resolve({ status: res.statusCode, headers: res.headers, raw }));
  }).on('error', reject);
});
// A server over a fresh copy; `env` is the server's own environment (what CONN_READER_* would be), `options` the options of create().
async function serve({ env = {}, options = {} } = {}) {
  const root = repoCopy();
  const port = await freePort();
  const server = await start({ root, port, worker: false, watch: false, env: { PATH: process.env.PATH, ...env }, ...options });
  return { root, port, close: () => server.close(), page: (name = OLD, query = '', headers = NAVIGATE) => get(port, name + query, headers) };
}

test('alias off (the default): the old address is the embedded page, as it always was', async () => {
  const t = await serve();
  try {
    const page = await t.page();
    assert.equal(page.status, 200);
    assert.match(page.raw, /EMBEDDED/);
    assert.match(page.raw, /content="[0-9a-f]{64}"/, 'with the token written in');
  } finally { t.close(); }
});

test('alias on: a tab opening the old address is sent to the lite page, keeping the query (the browser keeps the #fragment)', async () => {
  const t = await serve({ options: { liveAlias: true } });
  try {
    const sent = await t.page(OLD, '?conn=3&watch=1');
    assert.equal(sent.status, 302);
    assert.equal(sent.headers.location, LIVE + '?conn=3&watch=1');
    assert.ok(!sent.headers.location.includes('#'), 'no fragment in the Location, so the address\'s own (#s=..&m=..) is kept by the browser');
    assert.equal(sent.headers['cache-control'], 'no-store');
    assert.equal(sent.headers[COPY_HEADER], copyId(t.root), 'it still names the copy');
    assert.equal(sent.raw, '', 'no body: neither the page nor the token');
    assert.equal((await t.page(OLD)).headers.location, LIVE, 'no query, none added');
    // The page it is sent to is the lite page, served as ever.
    const lite = await t.page(LIVE);
    assert.equal(lite.status, 200);
    assert.match(lite.raw, /LITE/);
    assert.match(lite.raw, /content="[0-9a-f]{64}"/);
    // Nothing else moves: the answer sheet's page is as it was.
    assert.match((await t.page('/setup/transcript-reader/out/questionnaire.html')).raw, /SHEET/);
  } finally { t.close(); }
});

test('alias on: the guard still answers first (a foreign host, a cross-site request, a script\'s fetch)', async () => {
  const t = await serve({ options: { liveAlias: true } });
  try {
    assert.equal((await t.page(OLD, '', { Host: 'evil.example:' + t.port })).status, 403);
    assert.equal((await t.page(OLD, '', { 'Sec-Fetch-Site': 'cross-site' })).status, 403);
    assert.equal((await t.page(OLD, '', { 'Sec-Fetch-Site': 'same-origin', 'Sec-Fetch-Mode': 'cors', 'Sec-Fetch-Dest': 'empty' })).status, 403, 'only a tab opening the page is sent on');
    assert.equal((await t.page(OLD, '', { Origin: 'http://evil.example' })).status, 403);
  } finally { t.close(); }
});

test('the flags: CONN_READER_LIVE_ALIAS turns the alias on; CONN_READER_SKIP_EMBEDDED_PAGE on (a build that writes no embedded page) implies it; the option wins over both', async () => {
  const cases = [
    [{ CONN_READER_LIVE_ALIAS: '1' }, {}, true],
    [{ CONN_READER_LIVE_ALIAS: 'on' }, {}, true],
    [{ CONN_READER_LIVE_ALIAS: '0' }, {}, false],
    [{ CONN_READER_LIVE_ALIAS: '' }, {}, false],
    [{ CONN_READER_SKIP_EMBEDDED_PAGE: '1' }, {}, true],
    [{ CONN_READER_SKIP_EMBEDDED_PAGE: 'on' }, {}, true],
    [{ CONN_READER_SKIP_EMBEDDED_PAGE: 'TRUE' }, {}, true],
    [{ CONN_READER_SKIP_EMBEDDED_PAGE: '0' }, {}, false],
    [{ CONN_READER_SKIP_EMBEDDED_PAGE: 'off' }, {}, false],
    [{}, {}, false],
    [{ CONN_READER_LIVE_ALIAS: '1' }, { liveAlias: false }, false],
    [{ CONN_READER_SKIP_EMBEDDED_PAGE: '1' }, { liveAlias: false }, false],
    [{}, { liveAlias: true }, true],
  ];
  for (const [env, options, alias] of cases) {
    const t = await serve({ env, options });
    try { assert.equal((await t.page()).status, alias ? 302 : 200, JSON.stringify({ env, options })); } finally { t.close(); }
  }
});

test('a page of the old address that was never built does not answer 404 when the alias is on: the lite page answers there', async () => {
  const t = await serve({ options: { liveAlias: true } });
  try {
    const out = path.join(t.root, 'setup', 'transcript-reader', 'out');
    fs.renameSync(path.join(out, 'prototype.html'), path.join(out, 'prototype.html.moved'));
    assert.equal((await t.page()).status, 302);
  } finally { t.close(); }
});
