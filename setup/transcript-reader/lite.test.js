'use strict';

// Tests for the lite page: the reader page's code in mode "live" (out/live/index.html), which loads one conversation at a time from the objects
// each build writes beside it, and is served and live like the local page. Run from the repo root:
//   node --test setup/transcript-reader/lite.test.js
// Two parts. The server's routes for it (api.js) run on temporary files, with Herdr faked and no page of the 34 MB kind at all. The page's own
// rules (the two flags that replaced HOSTED, Follow, what a lazy page loads) are read from template.html as text and run on stand-ins, as
// layout.test.js and copy.test.js read the page. The build's side is test_live.py; hosted.js's is hosted.test.js.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const http = require('http');
const os = require('os');
const path = require('path');
const vm = require('vm');
const { spawnSync } = require('child_process');
const { create, TOKEN_HEADER, TOKEN_META } = require('./api');

const A = 'aaaaaaaa-1111-4111-8111-111111111111';
const B = 'bbbbbbbb-2222-4222-8222-222222222222';
const PAGE = '/setup/transcript-reader/out/live/index.html';
const OBJECTS = '/setup/transcript-reader/out/live/';
const FETCH = { 'Sec-Fetch-Site': 'same-origin', 'Sec-Fetch-Mode': 'cors', 'Sec-Fetch-Dest': 'empty' };
const NAVIGATE = { 'Sec-Fetch-Site': 'none', 'Sec-Fetch-Mode': 'navigate', 'Sec-Fetch-Dest': 'document' };

const shell = (title) => `<!doctype html><head>${TOKEN_META}<title>${title}</title></head><script id="payload" type="application/json">null</script>`;
const tokenIn = (html) => (html.match(/<meta name="reader-token" content="([^"]*)">/) || [])[1];

// A server over a temporary out/ folder holding what a build leaves for the lite page. There is no prototype.html and no prototype.stamp
// until a test writes them: the lite page needs neither. Herdr is not running (the fake answers that it is not).
async function start({ withPage = false, watch = false } = {}) {
  const base = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'reader-lite-')));
  const root = path.join(base, 'repo');
  const outDir = path.join(root, 'setup', 'transcript-reader', 'out');
  const home = path.join(base, 'home');
  const temp = path.join(base, 'temp');
  for (const dir of [path.join(outDir, 'live', 's'), path.join(outDir, 'live', 'n'), path.join(outDir, 'live', 'a'), home, temp]) fs.mkdirSync(dir, { recursive: true });
  const notes = path.join(home, 'notes.md');
  fs.writeFileSync(notes, '# Notes\n\nThe plan.\n');
  fs.writeFileSync(path.join(home, 'secret.txt'), 'not markdown');
  const live = path.join(outDir, 'live');
  fs.writeFileSync(path.join(live, 'index.html'), shell('lite page'));
  fs.writeFileSync(path.join(live, 'sheet.html'), shell('lite sheet'));
  fs.writeFileSync(path.join(live, 'index.json'), JSON.stringify({ as_of: 5, conversations: [{ id: A, object: `s/${A}.json`, stamp: 'x' }], sheets: { [A]: { object: `a/${A}.json`, stamp: 'y', list: [{ at: 1, open: 2, title: 'Two choices' }] } } }));
  fs.writeFileSync(path.join(live, 's', `${A}.json`), JSON.stringify({ id: A, exchanges: [{ at: 1, input: 'hello' }], documents: {} }));
  fs.writeFileSync(path.join(live, 'n', `${A}.json`), JSON.stringify({ id: A, from: 0, total: 1, earlier: [], exchanges: [{ at: 1, input: 'hello' }], documents: {} }));
  fs.writeFileSync(path.join(live, 'a', `${A}.json`), JSON.stringify({ questionnaires: [{ session: A, at: 1, title: 'Two choices', cards: [{ key: 'A1', question: 'Keep the intro?' }] }] }));
  fs.writeFileSync(path.join(live, 'md-files.json'), JSON.stringify({ aaaaaaaaaa: notes, bbbbbbbbbb: path.join(home, 'secret.txt') }));
  fs.writeFileSync(path.join(outDir, 'manifest.json'), JSON.stringify({ secret: true }));
  fs.writeFileSync(path.join(outDir, 'sessions.txt'), `${A}\n`);
  if (withPage) {
    fs.writeFileSync(path.join(outDir, 'prototype.html'), shell('reader'));
    fs.writeFileSync(path.join(outDir, 'prototype.stamp'), '5');
  }
  const runner = async () => ({ code: 1, stdout: '', stderr: 'herdr is not running', timedOut: false, truncated: false });
  let api;
  const server = http.createServer((req, res) => {
    if (api.handle(req, res)) return;
    fs.readFile(path.join(root, decodeURIComponent(req.url.split('?')[0])), (error, data) => {
      if (error) { res.writeHead(404, { 'X-Static': '1' }); res.end('static: not found'); return; }
      res.writeHead(200, { 'X-Static': '1' }); res.end(data);
    });
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const port = server.address().port;
  api = create({ root, outDir, port, runner, homeDir: home, tempRoots: [temp], claudeSessionsDir: path.join(base, 'sessions'), projectsDir: path.join(base, 'projects'), codexSessionsDir: path.join(base, 'codex'), pinsFile: path.join(base, 'pins.json'), starsFile: path.join(base, 'stars.json'), watch, sweepMs: 20 });
  const host = 'localhost:' + port;
  const request = ({ method = 'GET', path: urlPath, headers = {}, body }) => new Promise((resolve, reject) => {
    const payload = body === undefined ? undefined : JSON.stringify(body);
    const req = http.request({ agent: false, host: '127.0.0.1', port, method, path: urlPath, headers: { Host: host, ...headers, ...(payload !== undefined ? { 'Content-Length': Buffer.byteLength(payload) } : {}) } }, (res) => {
      const chunks = [];
      res.on('data', (chunk) => chunks.push(chunk));
      res.on('end', () => { const raw = Buffer.concat(chunks).toString('utf8'); let json = null; try { json = JSON.parse(raw); } catch { /* not json */ } resolve({ status: res.statusCode, headers: res.headers, raw, json }); });
    });
    req.on('error', reject);
    if (payload !== undefined) req.write(payload);
    req.end();
  });
  const open = (urlPath = PAGE, headers = {}) => request({ path: urlPath, headers: { ...NAVIGATE, ...headers } });
  const token = tokenIn((await open()).raw);
  const asPage = (urlPath, extra = {}) => request({ path: urlPath, headers: { ...FETCH, [TOKEN_HEADER]: token, ...extra } });
  const openMd = (id) => request({ method: 'POST', path: '/api/transcript-reader/md-open', headers: { Origin: 'http://' + host, 'Content-Type': 'application/json', [TOKEN_HEADER]: token }, body: { id } });
  return { base, home, temp, outDir, live, request, open, asPage, openMd, token, api, close: () => new Promise((resolve) => { api.close(); server.close(() => { fs.rmSync(base, { recursive: true, force: true }); resolve(); }); }) };
}

// ------------------------------------------------------------------------------------------------------------------------ the server

test('lite: the page opens in a tab like any page, with the token in its tag, and never in a frame or a script\'s fetch', async () => {
  const t = await start();
  try {
    const page = await t.open();
    assert.equal(page.status, 200);
    assert.equal(tokenIn(page.raw), t.token);
    assert.equal(page.headers['content-security-policy'], "frame-ancestors 'none'");
    assert.equal(page.headers['x-frame-options'], 'DENY');
    assert.equal(page.headers['cross-origin-opener-policy'], 'same-origin');
    assert.equal(page.headers['cache-control'], 'no-store');
    assert.equal(Object.keys(page.headers).some((name) => name.startsWith('access-control')), false);
    assert.match(fs.readFileSync(path.join(t.live, 'index.html'), 'utf8'), /content="__READER_TOKEN__">/, 'the built file never holds a token');
    assert.equal((await t.request({ path: PAGE, headers: { 'Sec-Fetch-Site': 'same-origin', 'Sec-Fetch-Mode': 'navigate', 'Sec-Fetch-Dest': 'iframe' } })).status, 403, 'framed');
    assert.equal((await t.request({ path: PAGE, headers: { 'Sec-Fetch-Site': 'same-origin', 'Sec-Fetch-Mode': 'cors', 'Sec-Fetch-Dest': 'empty' } })).status, 403, 'a script\'s fetch gets no page, so no token');
    assert.equal((await t.request({ path: PAGE, headers: { ...NAVIGATE, 'Sec-Fetch-Site': 'cross-site' } })).status, 403);
    assert.equal((await t.request({ path: PAGE, headers: { ...NAVIGATE, Host: 'evil.example:80' } })).status, 403);
  } finally { await t.close(); }
});

test('lite: its answer sheet opens in a tab the same way, with the token in its tag, and never in a frame or a script\'s fetch', async () => {
  const t = await start();
  try {
    const sheet = '/setup/transcript-reader/out/live/sheet.html';
    const page = await t.open(sheet);
    assert.equal(page.status, 200);
    assert.equal(tokenIn(page.raw), t.token);
    assert.match(page.raw, /lite sheet/);
    assert.equal(page.headers['content-security-policy'], "frame-ancestors 'none'");
    assert.equal(page.headers['x-frame-options'], 'DENY');
    assert.equal(page.headers['cache-control'], 'no-store');
    assert.equal((await t.request({ path: sheet, headers: { 'Sec-Fetch-Site': 'same-origin', 'Sec-Fetch-Mode': 'navigate', 'Sec-Fetch-Dest': 'iframe' } })).status, 403, 'framed');
    assert.equal((await t.request({ path: sheet, headers: { ...FETCH } })).status, 403, 'a script\'s fetch gets no page, so no token');
    assert.equal((await t.request({ path: sheet, headers: { ...NAVIGATE, Host: 'evil.example:80' } })).status, 403);
    fs.unlinkSync(path.join(t.live, 'sheet.html'));
    const missing = await t.open(sheet);
    assert.equal(missing.status, 404);
    assert.match(missing.raw, /reader\.py/);
  } finally { await t.close(); }
});

test('lite: a page that is not built yet says to run reader.py, not the hosted copy\'s sync', async () => {
  const t = await start();
  try {
    fs.unlinkSync(path.join(t.live, 'index.html'));
    const missing = await t.open();
    assert.equal(missing.status, 404);
    assert.match(missing.raw, /reader\.py/);
    assert.doesNotMatch(missing.raw, /sync\.py/);
  } finally { await t.close(); }
});

test('lite: the index, one conversation\'s object, its newest turns and its answer sheet\'s go to the page\'s own token-bearing fetch, and to nothing else', async () => {
  const t = await start();
  try {
    for (const name of ['index.json', `s/${A}.json`, `n/${A}.json`, `a/${A}.json`]) {
      const got = await t.asPage(OBJECTS + name);
      assert.equal(got.status, 200, name);
      assert.equal(got.raw, fs.readFileSync(path.join(t.live, name), 'utf8'), name);
      assert.equal(got.headers['content-type'], 'application/json; charset=utf-8');
      assert.equal(got.headers['cache-control'], 'no-store');
      assert.equal(Object.keys(got.headers).some((header) => header.startsWith('access-control')), false);
      for (const headers of [FETCH, { ...FETCH, [TOKEN_HEADER]: 'b'.repeat(64) }, NAVIGATE, { 'Sec-Fetch-Site': 'cross-site', [TOKEN_HEADER]: t.token }, { Origin: 'http://evil.example', [TOKEN_HEADER]: t.token }]) {
        const refused = await t.request({ path: OBJECTS + name, headers });
        assert.equal(refused.status, 403, name + ' ' + JSON.stringify(headers));
        assert.doesNotMatch(refused.raw, /hello|as_of/);
      }
    }
    assert.equal((await t.asPage(OBJECTS + `s/${B}.json`)).status, 404, 'a conversation with no object');
    assert.equal((await t.asPage(OBJECTS + `a/${B}.json`)).status, 404, 'a conversation with no answer sheet');
    assert.equal((await t.asPage(OBJECTS + `n/${B}.json`)).status, 404, 'a conversation with no newest object (a short one)');
  } finally { await t.close(); }
});

test('lite: its markdown listing, the manifest and any other name or spelling are never served, nor handed to the static handler', async () => {
  const t = await start();
  try {
    for (const name of ['md-files.json', 'manifest.json', 's/', 'n/', `n/${A}.jsonl`, 'n/../../manifest.json', 'n/sub/a.json', `n/${A}.tail.json`, `s/${A}.jsonl`, `s/../../manifest.json`, 'x/a.json', 'index.json.partial', 's/sub/a.json', 'a/', `a/${A}.jsonl`, 'a/../../manifest.json', 'a/sub/a.json', `a/.${A}.json.1.partial`, `d/${A}.json`, `t/${A}.json`, 'f/2026-W43.json']) {
      const response = await t.asPage(OBJECTS + name);
      assert.equal(response.headers['x-static'], undefined, name);
      assert.notEqual(response.status, 200, name);
      assert.doesNotMatch(response.raw, /aaaaaaaaaa|secret|hello/, name);
    }
    const plain = await t.request({ path: OBJECTS + 'md-files.json' });
    assert.equal(plain.headers['x-static'], undefined);
    assert.doesNotMatch(plain.raw, /notes/);
    const outer = await t.request({ path: '/setup/transcript-reader/out/manifest.json' });
    assert.equal(outer.headers['x-static'], undefined, 'out/ is the reader\'s whole');
  } finally { await t.close(); }
});

test('lite: the page, its objects, the state and the wait for builds are answered with no 34 MB page at all (nothing parses it)', async () => {
  const t = await start({ withPage: false, watch: true });
  try {
    assert.equal(fs.existsSync(path.join(t.outDir, 'prototype.html')), false);
    assert.equal((await t.open()).status, 200);
    assert.equal((await t.asPage(OBJECTS + 'index.json')).status, 200);
    assert.equal((await t.asPage(OBJECTS + `s/${A}.json`)).status, 200);
    const state = await t.asPage('/api/transcript-reader/state');
    assert.equal(state.status, 200);
    assert.equal(state.json.stamps.reader, null, 'no page, so no stamp: the lite page waits on the stamp the build writes after its objects');
    // The wait is answered the moment a stamp newer than the page's is written, which is what every build ends with.
    const waiting = t.asPage('/api/transcript-reader/events?reader=5&wait=20000');
    await new Promise((resolve) => setTimeout(resolve, 50));
    const written = Date.now();
    fs.writeFileSync(path.join(t.outDir, 'prototype.stamp'), '6');
    const answered = await waiting;
    assert.equal(answered.status, 200);
    assert.equal(answered.json.stamps.reader, 6);
    assert.ok(Date.now() - written < 2000, 'answered when the stamp was written, not when the wait ran out');
    assert.equal(fs.existsSync(path.join(t.outDir, 'prototype.html')), false, 'and still no page was read or made');
  } finally { await t.close(); }
});

test('lite: a markdown file a conversation names is opened as it is on disk now, through the same checks as every md-open', async () => {
  const t = await start();
  try {
    const opened = await t.openMd('aaaaaaaaaa');
    assert.equal(opened.status, 200, opened.raw);
    assert.equal(opened.json.text, '# Notes\n\nThe plan.\n');
    assert.equal(opened.json.name, 'notes.md');
    fs.writeFileSync(path.join(t.home, 'notes.md'), '# Notes\n\nRevised.\n');
    assert.equal((await t.openMd('aaaaaaaaaa')).json.text, '# Notes\n\nRevised.\n', 'as it is now, not as of the build');
    assert.equal((await t.openMd('bbbbbbbbbb')).status, 404, 'a listed file that is not markdown');
    assert.equal((await t.openMd('cccccccccc')).status, 404, 'an id no listing names');
    // The page's own listing is looked in first, and an id only the lite listing names is still found.
    fs.writeFileSync(path.join(t.outDir, 'md-files.json'), JSON.stringify({ dddddddddd: path.join(t.home, 'notes.md') }));
    assert.equal((await t.openMd('dddddddddd')).status, 200);
    assert.equal((await t.openMd('aaaaaaaaaa')).status, 200);
    // A file outside the home and temp folders is refused whoever lists it.
    const outside = path.join(t.base, 'outside.md');
    fs.writeFileSync(outside, 'secret');
    fs.writeFileSync(path.join(t.live, 'md-files.json'), JSON.stringify({ eeeeeeeeee: outside }));
    assert.equal((await t.openMd('eeeeeeeeee')).status, 403);
  } finally { await t.close(); }
});

// --------------------------------------------------------------------------------------------------------------------- the page

const PAGE_SOURCE = fs.readFileSync(path.join(__dirname, 'prototype', 'template.html'), 'utf8');
const lines = (re) => PAGE_SOURCE.split('\n').filter((line) => re.test(line));
const fnSource = (name) => PAGE_SOURCE.slice(PAGE_SOURCE.indexOf(`function ${name}(`), PAGE_SOURCE.indexOf('\n  }\n', PAGE_SOURCE.indexOf(`function ${name}(`)) + 5);
const filled = (mode) => {
  const done = spawnSync('python3', ['-I', '-c', 'import sys; sys.path.insert(0, sys.argv[1]); import build_prototype as b; sys.stdout.write(b.fill_template(b.TEMPLATE, "null", sys.argv[2])[0])', path.join(__dirname, 'prototype'), mode], { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 });
  assert.equal(done.status, 0, done.stderr);
  return done.stdout;
};

test('flags: one page, three modes, and two questions: does it load one conversation at a time (LAZY), and is there a laptop to ask (HOSTED)', () => {
  assert.ok(PAGE_SOURCE.includes('const MODE = "__MODE__";'));
  assert.ok(PAGE_SOURCE.includes('const LAZY = MODE === "hosted" || MODE === "live";'));
  assert.ok(PAGE_SOURCE.includes('const HOSTED = MODE === "hosted";'));
  for (const [mode, lazy, hosted] of [['local', false, false], ['hosted', true, true], ['live', true, false]]) {
    const page = filled(mode);
    assert.ok(page.includes(`const MODE = "${mode}";`), mode);
    const flags = vm.runInNewContext(`const MODE = "${mode}"; const LAZY = MODE === "hosted" || MODE === "live"; const HOSTED = MODE === "hosted"; [LAZY, HOSTED, LAZY && !HOSTED]`);
    assert.deepEqual([flags[0], flags[1]], [lazy, hosted], mode);
    assert.equal(page.includes('const hosted = (() => {'), lazy, mode + ': the loader is in every lazy page');
    assert.equal(page.includes('const hosted = null;'), !lazy, mode);
    assert.equal(page.includes('/*__'), false, mode + ': no slot left');
  }
});

test('flags: what loads lazily is asked of LAZY and what needs no laptop of HOSTED, never the other way round', () => {
  // The loader's calls that load an object: a line that makes one must not be reserved for the hosted copy alone.
  for (const line of lines(/hosted\.(conversation|index|data|fleet)\(/)) {
    if (/\bHOSTED\b/.test(line)) assert.match(line, /LAZY|\? hosted\.(prepare|index)/, 'a loader call under HOSTED alone would leave the lite page without its conversation: ' + line.trim());
  }
  assert.ok(PAGE_SOURCE.includes('const canLive = live.served && !HOSTED;'), 'the lite page is served: it can send, follow and sync');
  assert.ok(PAGE_SOURCE.includes('if (!HOSTED) live.poll(async () => {'));
  assert.ok(PAGE_SOURCE.includes('if (!HOSTED) live.waitForBuilds('));
  assert.ok(PAGE_SOURCE.includes('const queued = HOSTED ? await hosted.enqueue(sid, text) : null;'), 'a send is queued only for the hosted copy');
  assert.ok(PAGE_SOURCE.includes('await attach.deliver(sentPhotos'), 'and goes straight to the pane (live.send) otherwise, whatever loads lazily');
  assert.ok(PAGE_SOURCE.includes('const SEND_HANDOFF_KEY = HOSTED ?'));
  assert.ok(PAGE_SOURCE.includes('const READ_KEY = HOSTED ?'));
});

test('lite: a build is taken by reading the index and the one conversation on screen, never the page and never a delta of it', () => {
  const take = fnSource('takeBuild');
  assert.ok(take.includes('if (LAZY && !HOSTED) { await refreshLazy(now); return; }'));
  assert.ok(take.indexOf('refreshLazy(now)') < take.indexOf('live.delta('), 'the lazy page returns before the page\'s own delta and full page below it');
  const lazy = fnSource('refreshLazy');
  assert.match(lazy, /hosted\.index\(\)/);
  assert.match(lazy, /hosted\.conversation\(reading, \{ newest: windowed\.active && !wholeWanted\(\) \}\)/, 'a phone takes a build of the conversation it is on as its newest turns again, not the whole object');
  assert.doesNotMatch(lazy, /live\.(page|delta)\(/);
  assert.doesNotMatch(lazy, /DOMParser|JSON\.parse/);
});

test('lite: the page opens and polls without the hosted copy\'s sealed-copy steps, and its poll waits for its first index', () => {
  const boot = PAGE_SOURCE.slice(PAGE_SOURCE.indexOf('if (!LAZY) openReading(chooseOpening());'), PAGE_SOURCE.indexOf('async function reopenLost'));
  assert.ok(boot.includes('(HOSTED ? hosted.prepare().then(state => state === "locked" ? hosted.askPassphrase() : null) : Promise.resolve()).then(() => hosted.index())'), 'no passphrase, no worker, no stored copy');
  assert.deepEqual(boot.match(/\.to-sheet/g), ['.to-sheet'], 'the hosted copy\'s link is set once; the lite page\'s is painted for each conversation (paintSheetLink)');
  assert.ok(boot.indexOf('.to-sheet') < boot.indexOf('forgetDevice'), 'and that one is in the hosted branch, with the other hosted-only setup');
  assert.ok(boot.includes('started = true;'));
  assert.ok(boot.includes('if (!HOSTED) return;'), 'the lite page has the live poll and the wait for builds already, not the hosted copy\'s 30 seconds');
  assert.ok(PAGE_SOURCE.includes('let started = !LAZY;'));
  assert.ok(PAGE_SOURCE.includes('if (!started) return;'), 'the poll takes the state and nothing of the data before the index is in');
  assert.ok(PAGE_SOURCE.includes('stamps => started ? refreshData(false, stamps.reader) : undefined'));
  assert.ok(PAGE_SOURCE.includes('const SHEET_PAGE = HOSTED || MODE === "live" ? "sheet.html" : "questionnaire.html";'), 'the lite page has a sheet of its own beside it: it does not leave for the full reader\'s');
});

test('lite: a document has an object to load only in the hosted copy; a markdown file of the lite page is read through the server when opened', () => {
  const source = `const LAZY = true; ${PAGE_SOURCE.match(/const hasObject = .*;/)[0]} ${fnSource('missing')}`;
  const make = (documents, extra = {}) => vm.runInNewContext(`${source}\nmissing`, {
    state: { view: 'doc', session: 0, doc: 'd', ...extra }, data: { sessions: [{ exchanges: [] }], documents, fleet: null },
    fleetOn: () => false, onFilePage: () => true, pickDoc: () => 'd',
  });
  assert.equal(make({ d: { text: null, object: 'd/d.json' } })(), true, 'the hosted copy\'s document: its text is an object to load');
  assert.equal(make({ d: { lazy: true } })(), false, 'a lite page\'s markdown file: opened through md-open, nothing to load');
  assert.equal(make({ d: { kind: 'image', size: 3 } })(), false, 'a picture or a page: shown through image-open or html-open');
  assert.equal(make({ d: { text: '# loaded', object: 'd/d.json' } })(), false);
  assert.equal(vm.runInNewContext(`${source}\nmissing`, { state: { view: 'reader', session: 0 }, data: { sessions: [{ exchanges: null }], documents: {} }, fleetOn: () => false, onFilePage: () => false, pickDoc: () => null })(), true, 'a conversation not loaded yet');
});

// Connections. A browser keeps six open to one address, and a wait of 25 seconds holds its connection all that time. Conn's Watch view shows up to four lite
// pages at once, so a lite page that holds two waits (builds, and Claude's permission asks) fills the six at three columns: every other request of every
// column (the 2-second state poll, md-open for a document's text, a send) then queues until a wait runs out, up to 25 seconds, where the full page alone
// (two connections) opens a document at once. The lite page keeps the wait for builds only and takes the asks with short requests.
function permissionPage({ mode, hidden = false }) {
  const clock = { now: 1000000 };
  const calls = [];
  const painted = [];
  const loops = [];
  const answer = { rev: 1, write: true, asks: [{ id: 'a1', state: 'open' }] };
  const source = [PAGE_SOURCE.match(/const perm = \{.*\};/)[0], PAGE_SOURCE.match(/const PERM_SHORT = .*;/)[0], PAGE_SOURCE.match(/const PERM_LOOK_MS = .*;/)[0], fnSource('permNote'), 'async ' + fnSource('permPoll')].join('\n');
  const context = {
    MODE: mode, document: { hidden }, Date: { now: () => clock.now },
    live: { permissions: async (rev, signal, wait) => { calls.push({ rev, signal, wait }); return answer; } },
    paintAsks: (now) => painted.push(now), permLoop: () => loops.push(1),
  };
  vm.runInNewContext(`${source}\nthis.permNote = permNote; this.perm = perm; this.permPoll = permPoll;`, context);
  return { note: context.permNote, perm: context.perm, calls, painted, loops, clock, answer, settle: () => new Promise((resolve) => setImmediate(resolve)) };
}

test('connections: the lite page takes Claude\'s permission asks with short requests, never a 25-second wait', async () => {
  const t = permissionPage({ mode: 'live' });
  t.note({ rev: 1, open: {} });
  await t.settle();
  assert.deepEqual(t.calls, [{ rev: -1, signal: null, wait: 0 }], 'the first state poll that says the asks are on fetches the list once, with no wait');
  assert.deepEqual(t.loops, [], 'and starts no waiting loop');
  assert.deepEqual([t.perm.rev, t.perm.write, t.perm.asks.length, t.painted.length], [1, true, 1, 1]);
  t.note({ rev: 1, open: {} });
  await t.settle();
  assert.equal(t.calls.length, 1, 'the next state poll with the same revision asks for nothing');
  t.clock.now += 9000;
  t.note({ rev: 1, open: {} });
  await t.settle();
  assert.equal(t.calls.length, 1, 'still nothing inside PERM_LOOK_MS');
  t.clock.now += 1500;
  t.note({ rev: 1, open: {} });
  await t.settle();
  assert.equal(t.calls.length, 2, 'a page that has not asked in 10 seconds does (the server counts a page as looking for 30 seconds: permissions.js PRESENCE_MS)');
  assert.equal(t.painted.length, 1, 'the same revision draws nothing again');
  t.answer.rev = 2; t.answer.asks = [{ id: 'a1', state: 'allowed' }];
  t.note({ rev: 2, open: {} });
  await t.settle();
  assert.equal(t.calls.length, 3, 'a new revision in the state poll fetches the list at once, within the poll\'s 2 seconds');
  assert.deepEqual([t.perm.rev, t.perm.asks[0].state, t.painted.length], [2, 'allowed', 2]);
  assert.ok(t.calls.every((call) => call.wait === 0 && call.signal === null), 'every request of the lite page for the asks is a short one');
  assert.deepEqual(t.loops, []);
});

test('connections: a request still under way is not asked again, a hidden page asks nothing, and a server without the asks ends them', async () => {
  const slow = permissionPage({ mode: 'live' });
  slow.note({ rev: 1, open: {} });
  slow.note({ rev: 2, open: {} });
  await slow.settle();
  assert.equal(slow.calls.length, 1, 'one request at a time');
  const hidden = permissionPage({ mode: 'live', hidden: true });
  hidden.note({ rev: 1, open: {} });
  await hidden.settle();
  assert.deepEqual([hidden.calls.length, hidden.loops.length], [0, 0]);
  const gone = permissionPage({ mode: 'live' });
  gone.perm.asks = [{ id: 'old', state: 'open' }];
  gone.note({ rev: 1, open: {} });
  await gone.settle();
  gone.note(undefined);
  assert.deepEqual([gone.perm.on, gone.perm.asks.length, gone.painted.length], [false, 0, 2]);
});

test('connections: the full page and the hosted copy keep the long wait for asks (one page alone has the connections for it)', async () => {
  for (const mode of ['local', 'hosted']) {
    const t = permissionPage({ mode });
    t.note({ rev: 1, open: {} });
    await t.settle();
    assert.deepEqual([t.loops.length, t.calls.length], [1, 0], mode + ': permLoop starts, no short request');
  }
  assert.ok(PAGE_SOURCE.includes('const PERM_SHORT = MODE === "live";'), 'only the page that runs several at once');
  assert.ok(PAGE_SOURCE.includes('else if (perm.on && !PERM_SHORT) permLoop();'), 'coming back to the tab does not start the long wait on the lite page either');
});

// Follow. The local page follows Herdr unless it was turned off; the lite page is opened on one conversation and stays there until Follow is turned on for it.
function followStartup({ mode, saved }) {
  const from = PAGE_SOURCE.indexOf('const FOLLOW_KEY =');
  const to = PAGE_SOURCE.indexOf('\n', PAGE_SOURCE.indexOf('state.follow = MODE === "live"', from));
  const keys = [];
  const localStorage = { getItem: (key) => { keys.push(key); return saved === undefined ? null : saved; } };
  const state = { follow: true };
  vm.runInNewContext(PAGE_SOURCE.slice(from, to), { MODE: mode, state, localStorage });
  return { follow: state.follow, key: keys[0] };
}

test('follow: the local page follows unless it was turned off; the lite page does not until it is turned on, in a setting of its own', () => {
  assert.deepEqual(followStartup({ mode: 'local' }), { follow: true, key: 'tr-follow' });
  assert.equal(followStartup({ mode: 'local', saved: '0' }).follow, false);
  assert.equal(followStartup({ mode: 'hosted' }).follow, true);
  assert.deepEqual(followStartup({ mode: 'live' }), { follow: false, key: 'tr-live-follow' });
  assert.equal(followStartup({ mode: 'live', saved: '1' }).follow, true);
  assert.equal(followStartup({ mode: 'live', saved: '0' }).follow, false);
  assert.ok(PAGE_SOURCE.includes('localStorage.setItem(FOLLOW_KEY, state.follow ? "1" : "0")'), 'turning it on or off is kept under the same key it is read from');
});

// the owner, 2026-11-18: three Watch columns under the headers of three leaders all showed one conversation, and every message box said "To leader-demo". The lite page follows the pane
// Herdr has focused when its Follow setting is on, the setting is one (`tr-live-follow`) for every lite page of the reader's address, and every column drew the switch: a column is
// pinned to the conversation its address names (?watch=1) and never follows. e2e/watch-follow-check.js is the same in a browser, with the focus moving.
test('follow: a Watch column never follows Herdr, whatever the stored setting says, and cannot be switched to', () => {
  const pin = 'if (WATCH) state.follow = false;';
  const at = PAGE_SOURCE.indexOf(pin);
  assert.ok(at > PAGE_SOURCE.indexOf('const FOLLOW_KEY ='), 'the pin comes after the stored setting is read, so it wins');
  for (const [WATCH, expected] of [[true, false], [false, true]]) {
    const state = { follow: true };
    vm.runInNewContext(pin, { WATCH, state });
    assert.equal(state.follow, expected, `WATCH ${WATCH}: the setting is ${expected ? 'kept' : 'overridden'}`);
  }
  // The switch does nothing in a column: no change and nothing written to the shared setting. Elsewhere it still turns Follow on and off.
  for (const [WATCH, expected, writes] of [[true, false, 0], [false, true, 1]]) {
    const state = { follow: false }, link = { seenFocus: { seq: 5, session_id: 'a' } }, written = [];
    let drawn = 0;
    const toggle = vm.runInNewContext(`${fnSource('toggleFollow')}\ntoggleFollow`, { WATCH, state, link, followedMachine: () => null, FOLLOW_KEY: 'tr-live-follow', localStorage: { setItem: (k, v) => written.push([k, v]) }, render: () => { drawn += 1; } });
    toggle();
    assert.deepEqual({ follow: state.follow, writes: written.length }, { follow: expected, writes }, `WATCH ${WATCH}`);
  }
  assert.ok(PAGE_SOURCE.includes('follow.hidden = WATCH || !canLive;'), 'the Follow Herdr button of the controls is not drawn in a column');
  assert.ok(PAGE_SOURCE.includes('quick.hidden = WATCH || !canLive || state.view !== "reader";'), 'nor is the Follow switch of the folded header');
});

// the owner, 2026-11-18, a blank page for an HTML file: a file the server cannot find any more says where the reply named it and where the reader looked, and what to do when it only lives on a
// branch of a repository that is not checked out. Any other answer of the server is shown as the server worded it.
test('a view says plainly that a file is gone, where it was named and looked for; other refusals keep the server\'s words', () => {
  const goneNote = vm.runInNewContext(`${fnSource('goneNote')}\ngoneNote`, {});
  const gone = Object.assign(new Error('That file is gone.'), { code: 'gone', status: 404 });
  const note = goneNote(gone, { mention: '02-Projects/x/board.html', path: '/home/me/repo/02-Projects/x/board.html' });
  assert.ok(note.startsWith('That file is gone.'));
  assert.ok(note.includes('"02-Projects/x/board.html"') && note.includes('/home/me/repo/02-Projects/x/board.html') && note.includes('nothing is there now'));
  assert.ok(note.includes('branch of a repository that is not checked out'), 'it says what to do for a file that only exists on a branch');
  assert.ok(goneNote(gone, {}).includes('nothing is there now'), 'a document without its mention or path still says it is gone');
  assert.equal(goneNote(Object.assign(new Error('That file is too big to show.'), { code: 'too_big' }), { mention: 'a.html', path: '/a.html' }), 'That file is too big to show.');
  assert.equal(goneNote(new Error('The server answered 500.'), {}), 'The server answered 500.');
  assert.equal(goneNote(null, {}), 'The file could not be opened.');
  assert.ok(PAGE_SOURCE.includes('frame.replaceChildren($("div", "htmlnote", goneNote(e, d)));'), 'the HTML view and the picture view both use it');
});

// Follow with its helpers and the page's machines.js. These sessions are all this machine's own; two machines are peerfollow.test.js.
const FOLLOW_SOURCE = ['followedMachine', 'followedFocus', 'followedHerdr', 'applyFocus'].map(fnSource).join('\n');
const MACHINES_SOURCE = fs.readFileSync(path.join(__dirname, 'prototype', 'machines.js'), 'utf8');

function focusWorld({ follow, first = true, keepOpening = true, loaded = true }) {
  const calls = [];
  const sessions = [{ id: 'a', ids: ['a'], exchanges: loaded ? [] : null }, { id: 'b', ids: ['b'], exchanges: loaded ? [] : null }];
  const world = {
    link: { focus: null, machineFocus: {}, followed: undefined, seenFocus: null, seen: false, first, keepOpening, want: null, held: null }, state: { follow, session: 0, view: 'reader' },
    data: { sessions }, writing: () => false, look: { open: false }, renderDock: () => calls.push('dock'), setAddress: () => calls.push('address'),
    whenReady: (show) => { calls.push('whenReady'); show(); }, render: () => calls.push('render'), showLatest: () => calls.push('latest'),
  };
  const apply = vm.runInNewContext(`${MACHINES_SOURCE}\n${FOLLOW_SOURCE}\napplyFocus`, world);
  return { world, apply, calls };
}

test('follow: the first focus a page sees is its own opening, even with Follow off, so turning Follow on goes where Herdr is now', () => {
  const { world, apply, calls } = focusWorld({ follow: false });
  world.link.focus = { seq: 1, session_id: 'b', label: 'beta' };
  apply();
  assert.equal(world.link.first, false, 'seen, though not followed');
  assert.equal(world.state.session, 0, 'Follow is off: it stays');
  world.state.follow = true;
  world.link.seenFocus = null;  // toggleFollow
  apply();
  assert.equal(world.state.session, 1, 'and Follow on switches to the pane Herdr has focused');
  assert.deepEqual(calls.slice(-4), ['address', 'whenReady', 'render', 'latest']);
});

test('follow: a page opened on a conversation by its address keeps it for the first focus when Follow is on, and follows the next', () => {
  const { world, apply } = focusWorld({ follow: true });
  world.link.focus = { seq: 1, session_id: 'b', label: 'beta' };
  apply();
  assert.equal(world.state.session, 0, 'the address wins over the first focus');
  world.link.focus = { seq: 2, session_id: 'b', label: 'beta' };
  apply();
  assert.equal(world.state.session, 1);
});

test('follow: a conversation not loaded yet is loaded before it is drawn and scrolled to its newest turn', () => {
  const order = [];
  const { world, apply } = focusWorld({ follow: true, first: false, loaded: false });
  world.whenReady = (show) => { order.push('load'); Promise.resolve().then(show); };
  world.render = () => order.push('render');
  world.showLatest = () => order.push('latest');
  world.link.focus = { seq: 3, session_id: 'b', label: 'beta' };
  apply();
  assert.deepEqual(order, ['load'], 'nothing is drawn or scrolled until the load is done');
  return Promise.resolve().then(() => assert.deepEqual(order, ['load', 'render', 'latest']));
});

// --------------------------------------------------------------------------------------------------- landing on a message (#s=<id>&m=<turn>)

// What a list of open asks opens (Conn's rows, its columns): the conversation scrolled to the asking reply, which flashes once. The page's
// own rules, run on stand-ins. The browser's side (the scroll, the outline that fades) is e2e/message-link-check.js, which opens the lite page.
const ADDRESS = vm.runInNewContext(fs.readFileSync(path.join(__dirname, 'prototype', 'address.js'), 'utf8') + '\naddress', { String, Array });
function landing({ hash, exchanges }) {
  const calls = [];
  const world = {
    address: ADDRESS, location: { hash }, link: { message: null, listing: null }, state: { session: 0 }, renderLive: () => calls.push('notice'),
    data: { sessions: [{ id: 'aaaaaaaa-1111', ids: ['aaaaaaaa-1111'], exchanges }] }, messageGone: (id) => ({ text: `gone ${id}` }),
    landOnMessage: (si, index) => calls.push(['land', si, index]),
  };
  // chooseOpening's one line for it: the message is taken from the address when the conversation it names is the one that opened.
  const asked = ADDRESS.parse(hash) || {};
  world.link.message = asked.message ? asked.message : null;
  vm.runInNewContext(`${fnSource('followOpeningMessage')}\nfollowOpeningMessage();`, world);
  return { world, calls };
}
const TURNS = [{ uid: 't0000000001aaaa' }, { uid: 't0000000002bbbb' }, { uid: 't0000000003cccc' }];

test('landing: the page opened on #s=<id>&m=<turn> lands on that turn once its conversation is on screen, by the whole id or its first characters', () => {
  assert.deepEqual(landing({ hash: '#s=aaaaaaaa&m=t0000000002bbbb', exchanges: TURNS }).calls, [['land', 0, 1]]);
  assert.deepEqual(landing({ hash: '#s=aaaaaaaa&m=t0000000003', exchanges: TURNS }).calls, [['land', 0, 2]], 'a cut-short id names the turn it starts');
  const { world, calls } = landing({ hash: '#s=aaaaaaaa', exchanges: TURNS });
  assert.deepEqual(calls, [], 'no message in the address: the conversation opens at its newest turn, as before');
  assert.equal(world.link.listing, null);
});

test('landing: a message the conversation does not hold is said so, and nothing is scrolled', () => {
  const { world, calls } = landing({ hash: '#s=aaaaaaaa&m=tffffffffffff', exchanges: TURNS });
  assert.deepEqual(calls, ['notice']);
  assert.match(world.link.listing.text, /gone tffffffffffff/);
});

test('landing: the lite page and the full page share it: both open a conversation through openReading, which follows the address\'s message, and a lazy page does it once the conversation has loaded', () => {
  const lite = filled('live');
  assert.ok(lite.includes('followOpeningMessage();'), 'the call is in the page every mode is made from');
  assert.ok(fnSource('openReading').includes('followOpeningMessage();'), 'openReading ends on it');
  assert.match(lite, /whenReady\(\(\) => \{\s*openReading\(saved\);/, 'a lazy page (the lite page) opens after the conversation is loaded, so the turn is there to find');
  assert.ok(PAGE_SOURCE.includes('link.message = asked.message && (fromHash >= 0 || link.opening) ? asked.message : null;'), 'the address names a conversation that is on the page');
  assert.ok(fnSource('landOnMessage').includes('classList.add("is-linked")'), 'the reply is outlined');
  assert.match(PAGE_SOURCE, /\.is-linked \{ animation: linked 2\.8s ease-out;/, 'by an animation that ends: it flashes once and does not stay lit');
  assert.ok(lite.includes('async function followAddress()'), 'and an address that arrives while the page is open is followed in place');
});

// --------------------------------------------------------------------------------------------------- the answer sheet in the lite page

// The title bar's "Answer sheet" link goes to the sheet of the conversation on screen, and only where it has one.
function sheetLink({ mode, sheets, session = { id: 'aaaaaaaa-1111-4111-8111-111111111111' } }) {
  const anchor = { style: { display: '' }, href: 'questionnaire.html' };
  const world = { MODE: mode, SHEET_PAGE: mode === 'local' ? 'questionnaire.html' : 'sheet.html', encodeURIComponent, state: { session: 0 }, data: { sessions: [session], sheets }, document: { querySelector: (selector) => (selector === '.to-sheet' ? anchor : null) } };
  vm.runInNewContext(`${fnSource('paintSheetLink')}\npaintSheetLink();`, world);
  return anchor;
}

test('sheet: the lite page\'s title bar link goes to this conversation\'s sheet, and is not there for a conversation with none', () => {
  assert.deepEqual(sheetLink({ mode: 'live', sheets: { [A]: { object: `a/${A}.json` } } }), { style: { display: '' }, href: 'sheet.html#s=aaaaaaaa' });
  assert.deepEqual(sheetLink({ mode: 'live', sheets: {} }), { style: { display: 'none' }, href: 'questionnaire.html' });
  assert.equal(sheetLink({ mode: 'live', sheets: { [B]: {} } }).style.display, 'none', 'another conversation\'s sheet is not this one\'s');
  // The sheet lists the conversation on screen's sheets only, on the full reader and the hosted copy too (2026-11-08).
  assert.deepEqual(sheetLink({ mode: 'local', sheets: {} }), { style: { display: '' }, href: 'questionnaire.html#s=aaaaaaaa' }, 'the full reader\'s link is always there, and names the conversation');
  assert.deepEqual(sheetLink({ mode: 'hosted', sheets: { [A]: {} } }), { style: { display: '' }, href: 'sheet.html#s=aaaaaaaa' }, 'the hosted copy\'s too');
});

test('sheet: a reply\'s "Answer sheet" link opens the lite page\'s own sheet, in the same window, on that questionnaire', () => {
  assert.ok(PAGE_SOURCE.includes('if (sheetLink) sheetLink.href = SHEET_PAGE + "#q=" + encodeURIComponent(ex.sheet);'));
  assert.doesNotMatch(PAGE_SOURCE, /\.\.\/questionnaire\.html/, 'nothing sends the lite page to the full reader\'s sheet');
  assert.doesNotMatch(PAGE_SOURCE.match(/const sheetLink = .*\n/)[0], /target|_blank/, 'a link in a column stays in it');
});

const SHEET_SOURCE = fs.readFileSync(path.join(__dirname, 'prototype', 'questionnaire.html'), 'utf8');
const sheetFilled = (mode) => {
  const done = spawnSync('python3', ['-I', '-c', 'import sys; sys.path.insert(0, sys.argv[1]); import build_prototype as b; sys.stdout.write(b.fill_template(b.SHEET_TEMPLATE, "null", sys.argv[2])[0])', path.join(__dirname, 'prototype'), mode], { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 });
  assert.equal(done.status, 0, done.stderr);
  return done.stdout;
};

test('sheet: one page, three modes, and the same two questions as the reader page: loads lazily (LAZY), and is there a laptop to ask (HOSTED)', () => {
  assert.ok(SHEET_SOURCE.includes('const MODE = "__MODE__";'));
  assert.ok(SHEET_SOURCE.includes('const LAZY = MODE !== "local";'));
  assert.ok(SHEET_SOURCE.includes('const HOSTED = MODE === "hosted";'));
  for (const [mode, lazy] of [['local', false], ['hosted', true], ['live', true]]) {
    const page = sheetFilled(mode);
    assert.ok(page.includes(`const MODE = "${mode}";`), mode);
    assert.equal(page.includes('const hosted = (() => {'), lazy, mode + ': the loader is in every lazy sheet');
    assert.equal(page.includes('/*__'), false, mode + ': no slot left');
  }
});

test('sheet: what loads lazily is asked of LAZY and what needs a laptop to queue for of HOSTED, so the lite sheet sends straight to the pane', () => {
  assert.ok(SHEET_SOURCE.includes('let data = LAZY ? { generated: 0, questionnaires: [] } : JSON.parse('));
  assert.ok(SHEET_SOURCE.includes('if (!LAZY) openLinked();'));
  assert.ok(SHEET_SOURCE.includes('(HOSTED ? hosted.prepare().then(state => state === "locked" ? hosted.askPassphrase() : null) : Promise.resolve()).then(() => hosted.index())'), 'no passphrase for the lite page\'s plain files');
  assert.ok(SHEET_SOURCE.includes('const queued = await hosted.enqueue(q.session, text);'));
  const send = SHEET_SOURCE.slice(SHEET_SOURCE.indexOf('async function sendAnswers()'), SHEET_SOURCE.indexOf('async function watchReceipt'));
  assert.ok(send.indexOf('if (HOSTED) {') >= 0 && send.indexOf('if (HOSTED) {') < send.indexOf('hosted.enqueue'), 'only the hosted copy queues');
  assert.ok(send.indexOf('await live.send(q.session, text)') > send.indexOf('hosted.enqueue'), 'and every other mode sends through the server\'s own send, with its checks');
  assert.ok(SHEET_SOURCE.includes('if (!HOSTED) live.poll(async () => {'), 'the lite sheet polls Herdr\'s state for the pane to send to, as the local sheet does');
  assert.ok(SHEET_SOURCE.includes('if (!HOSTED) live.waitForBuilds('));
  assert.ok(SHEET_SOURCE.includes('line.hidden = !HOSTED || !data.generated;'), 'the "laptop asleep" line is the hosted copy\'s alone');
  const renderSend = SHEET_SOURCE.slice(SHEET_SOURCE.indexOf('function renderSend()'), SHEET_SOURCE.indexOf('async function sendAnswers()'));
  assert.ok(renderSend.indexOf('if (HOSTED) {') < renderSend.indexOf('if (!live.served)'), 'the local checks (a live pane that is not at a prompt) are what every other mode shows');
});

// The part of the sheet that scopes its list to one conversation and finds the way back.
function sheetScope(hash, mode = 'live') {
  const part = (from, to) => SHEET_SOURCE.slice(SHEET_SOURCE.indexOf(from), SHEET_SOURCE.indexOf(to));
  const source = [part('const sessionOfAddress', '/* rules:end */'), part('const addressed = ', 'qs = data.questionnaires'), part('const inConversation', '// The list from the index: one entry per questionnaire')].join('\n');
  return vm.runInNewContext(`${source}\n({ onlySession, inConversation })`, { URLSearchParams, location: { hash }, MODE: mode, String });
}

test('sheet: the lite sheet shows the conversation its address names and no other (#q=<session 8>:<time>, or #s=<session>)', () => {
  const index = { conversations: [{ id: A, ids: ['00000000-0000-4000-8000-000000000000', A] }, { id: B, ids: [B] }] };
  for (const hash of ['#q=aaaaaaaa%3A1793860599', '#q=aaaaaaaa:1793860599', '#s=aaaaaaaa', '#s=aaaaaaaa-1111-4111-8111-111111111111&q=aaaaaaaa:5']) {
    const scope = sheetScope(hash);
    assert.equal(scope.inConversation(index, A), true, hash);
    assert.equal(scope.inConversation(index, B), false, hash);
  }
  assert.equal(sheetScope('#s=00000000').inConversation(index, A), true, 'an older session of the conversation names it too');
  const all = sheetScope('');
  assert.equal(all.onlySession, '');
  assert.equal(all.inConversation(index, A) && all.inConversation(index, B), true, 'with no address it lists every sheet');
});

test('sheet: the hosted copy\'s sheet and the full reader\'s are scoped by their address the same way (2026-11-08), and list every conversation\'s only with none', () => {
  for (const mode of ['hosted', 'local']) {
    assert.equal(sheetScope('#q=aaaaaaaa:1', mode).onlySession, 'aaaaaaaa', mode);
    assert.equal(sheetScope('#s=aaaaaaaa', mode).onlySession, 'aaaaaaaa', mode);
    assert.equal(sheetScope('', mode).onlySession, '', mode);
  }
});

test('sheet: the way back is the conversation the sheet is of (the hosted copy\'s is its reader), and a build is taken from the lite index where it stands', () => {
  assert.ok(SHEET_SOURCE.includes('back.href = (LAZY ? "index.html" : "prototype.html") + (onlySession ? "#s=" + encodeURIComponent(onlySession.slice(0, 8)) : "");'));
  assert.ok(SHEET_SOURCE.includes('if (LAZY && !HOSTED) back.textContent = onlySession ? "← Conversation" : "← Conversations";'));
  const refresh = SHEET_SOURCE.slice(SHEET_SOURCE.indexOf('async function refreshLive()'), SHEET_SOURCE.indexOf('// Served, the sheet takes in a rebuild where it is'));
  assert.match(refresh, /hosted\.index\(\)/);
  assert.match(refresh, /hosted\.pageChanged\(next\.sheet_template\)/, 'new page code reloads it');
  assert.doesNotMatch(refresh, /live\.page\(|DOMParser/, 'never the page again: the index and the sheet\'s object');
  assert.ok(SHEET_SOURCE.includes('const idle = () => !(document.activeElement && document.activeElement.tagName === "TEXTAREA") && !sendOnce.busy();'), 'a build is not taken while a box is typed in or a send is under way');
});

// --------------------------------------------------------------------------------------------------- a session the reader does not list (2026-11-08)

test('an address that names a session the reader does not list opens it as itself, empty, with no message box: never another conversation', () => {
  assert.ok(PAGE_SOURCE.includes('function noTranscript(id, label, why = "none") {'));
  assert.ok(PAGE_SOURCE.includes('placeholder: true, why, label: label || "", kept: Date.now() / 1000'), 'a kept session, so it leaves the list when another is shown');
  // a fresh load (chooseOpening) and an address followed in the open page (followAddress) both go to it
  assert.ok(PAGE_SOURCE.includes('const placeholder = wanted && fromHash < 0 && !link.opening;'));
  assert.ok(PAGE_SOURCE.includes('placeholder ? noTranscript(wanted, "", closedHere ? "closed" : "none") : fromSaved >= 0'), 'before the list\'s own first conversation');
  assert.ok(PAGE_SOURCE.includes('si = noTranscript(asked.session, "", hand ? "closed" : "none");'));
  assert.doesNotMatch(PAGE_SOURCE, /so this stays on the conversation open\.` \}; renderLive\(\); return; \}\n    \}/, 'the notice that it stays on the conversation open is gone');
  // a live tab whose agent has written no transcript yet (add-tab answers no_log)
  assert.ok(PAGE_SOURCE.includes('if (e.code === "no_log") {'));
  // no message box for it, no star, nothing that goes between turns, and the build that lists it opens it in place
  assert.ok(PAGE_SOURCE.includes('&& !data.sessions[state.session].placeholder ? data.sessions[state.session] : null;'), 'the dock is hidden');
  assert.ok(PAGE_SOURCE.includes('btn.hidden = !session || Boolean(session.placeholder);'));
  assert.ok(PAGE_SOURCE.includes('(reading && reading.placeholder && (s.ids || [s.id]).some(id => id.startsWith(sid)))'), 'the address may be 8 characters of the id the build lists');
});
