'use strict';

// Tests for the search box and the pinned folders of Files > Folder, as the server answers them (api.js: dir-find and folder-pins). The rules for a query and for ranking names are
// foldersearch.test.js's and the file the pins are kept in is folderpins.test.js's; here is what the routes do with them over real folders: what may be searched or pinned, what a search
// leaves out and never opens, how a pinned folder that is gone says so, and the guard. The phone's side is in tailnet.test.js. Run from the repo root:
//   node --test setup/transcript-reader/folderfind.test.js
// Everything is temporary files (a fake home folder and temp folder, a folder outside both) left for the system to clear. No real session, pane or page is read, and Herdr is never asked.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const http = require('http');
const os = require('os');
const path = require('path');
const { create, TOKEN_HEADER } = require('./api');

const SECRET_TEXT = 'API_TOKEN=s3cr3t-value-that-must-never-be-sent\n';

async function start({ maxFinds, outDir: givenOut, base: givenBase } = {}) {
  const base = givenBase || fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'reader-folderfind-')));
  const dirs = { home: path.join(base, 'home'), temp: path.join(base, 'temp'), outside: path.join(base, 'outside'), repo: path.join(base, 'repo') };
  const outDir = givenOut || path.join(dirs.repo, 'setup', 'transcript-reader', 'out');
  if (!givenBase) {
    for (const dir of Object.values(dirs)) fs.mkdirSync(dir, { recursive: true });
    fs.mkdirSync(outDir, { recursive: true });
    const w = (...parts) => path.join(dirs.home, ...parts);
    const put = (file, text = 'x\n') => { fs.mkdirSync(path.dirname(file), { recursive: true }); fs.writeFileSync(file, text); };
    // ~/work/plan/module4-build has a folder named engines, a file and a dependency folder with one too; ~/work/plan/docs/engines is another folder of that name.
    put(w('work', 'plan', 'module4-build', 'engines', 'a.md'), '# a\n');
    put(w('work', 'plan', 'module4-build', 'engine-notes.txt'), 'notes\n');
    put(w('work', 'plan', 'module4-build', 'node_modules', 'engine-dep', 'index.js'));
    put(w('work', 'plan', 'module4-build', 'node_modules', 'engines.md'));
    put(w('work', 'plan', 'module4-build', '.git', 'engine-ref'));
    put(w('work', 'plan', 'docs', 'engines', 'b.md'), '# b\n');
    put(w('work', 'plan', 'docs', 'Engine Room', 'c.md'), '# c\n');
    put(w('work', 'plan', 'MAP.md'), '# map\n');
    put(w('work', '.hidden-engine', 'd.md'), '# d\n');
    put(w('top.md'));
    put(w('Library', 'engine-lib', 'x'));
    put(w('Documents', 'engine-doc', 'x'));
    put(w('.ssh', 'known.hosts'), SECRET_TEXT);
    put(w('work', 'plan', 'module4-build', '.env'), SECRET_TEXT);
    put(path.join(dirs.outside, 'engines', 'elsewhere.md'), '# outside\n');
    put(path.join(dirs.temp, 'proj', 'engine-temp', 'z.md'), '# temp\n');
    fs.symlinkSync(path.join(dirs.outside, 'engines'), w('work', 'engine-link-out'));
    fs.symlinkSync(w('work', 'plan', 'docs'), w('work', 'docs-link'));
  }
  let clock = Date.now();
  let api;
  const server = http.createServer((req, res) => { if (!api.handle(req, res)) { res.writeHead(404); res.end('not here'); } });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const port = server.address().port;
  api = create({ root: dirs.repo, port, outDir, homeDir: dirs.home, tempRoots: [dirs.temp], now: () => clock, claudeSessionsDir: path.join(base, 'sessions'), pinsFile: path.join(base, 'pins.json'), ...(maxFinds === undefined ? {} : { maxFinds }) });
  const host = 'localhost:' + port;
  const origin = 'http://' + host;
  const request = ({ method = 'GET', path: urlPath, headers = {}, body }) => new Promise((resolve, reject) => {
    const payload = body === undefined ? undefined : JSON.stringify(body);
    const req = http.request({ agent: false, host: '127.0.0.1', port, method, path: urlPath, headers: { Host: host, ...headers, ...(payload !== undefined ? { 'Content-Length': Buffer.byteLength(payload) } : {}) } }, (res) => {
      const chunks = [];
      res.on('data', (chunk) => chunks.push(chunk));
      res.on('end', () => { const bytes = Buffer.concat(chunks); let json = null; try { json = JSON.parse(bytes.toString('utf8')); } catch { /* not json */ } resolve({ status: res.statusCode, headers: res.headers, raw: bytes.toString('utf8'), json }); });
    });
    req.on('error', reject);
    if (payload !== undefined) req.write(payload);
    req.end();
  });
  fs.mkdirSync(outDir, { recursive: true });
  fs.writeFileSync(path.join(outDir, 'prototype.html'), `<!doctype html><head><meta name="reader-token" content="__READER_TOKEN__"></head>`);
  const page = await request({ path: '/setup/transcript-reader/out/prototype.html', headers: { 'Sec-Fetch-Site': 'none', 'Sec-Fetch-Mode': 'navigate', 'Sec-Fetch-Dest': 'document' } });
  const token = page.raw.match(/content="([0-9a-f]{64})"/)[1];
  const post = (command, body, headers = {}) => request({ method: 'POST', path: '/api/transcript-reader/' + command, headers: { Origin: origin, 'Content-Type': 'application/json', [TOKEN_HEADER]: token, ...headers }, body });
  const get = (command, headers = {}) => request({ path: '/api/transcript-reader/' + command, headers: { [TOKEN_HEADER]: token, ...headers } });
  const w = (...parts) => path.join(dirs.home, ...parts);
  return {
    base, dirs, outDir, request, token, post, get, origin, host, port, api, w,
    find: (p, q, headers) => post('dir-find', { path: p, q }, headers),
    pin: (p) => post('folder-pins', { op: 'add', path: p }),
    unpin: (p) => post('folder-pins', { op: 'remove', path: p }),
    clock: { tick: (ms) => { clock += ms; } },
    close: () => new Promise((resolve) => server.close(() => { api.close(); resolve(); })),
  };
}

const rel = (t, r) => r.json.results.map((e) => path.relative(t.dirs.home, e.path) || '.');

test('dir-find: the answer is the folder searched (real path, as shown, its name), the words as typed, the results best first with where each is, and whether it was cut', async () => {
  const t = await start();
  try {
    const r = await t.find(t.w('work'), '  Engine  ');
    assert.equal(r.status, 200, r.raw);
    assert.equal(r.json.path, t.w('work'));
    assert.equal(r.json.shown, '~/work');
    assert.equal(r.json.name, 'work');
    assert.equal(r.json.q, 'Engine');
    assert.equal(r.json.truncated, false);
    assert.equal(r.json.partial, false);
    assert.equal(r.headers['cache-control'], 'no-store');
    assert.deepEqual(Object.keys(r.headers).filter((name) => name.startsWith('access-control')), []);
    assert.deepEqual(rel(t, r), [
      'work/plan/docs/engines',                       // the word starts the name, a folder, and docs is read before module4-build
      'work/plan/module4-build/engines',
      'work/plan/docs/Engine Room',                   // any case, longer
      'work/plan/module4-build/engine-notes.txt',     // a file comes after the folders of its tier
      'work/.hidden-engine',                          // the word starts a part of the name, so after the ones that start with it
    ]);
    assert.deepEqual(r.json.results.map((e) => [e.name, e.kind, e.where]), [
      ['engines', 'dir', 'plan/docs'], ['engines', 'dir', 'plan/module4-build'], ['Engine Room', 'dir', 'plan/docs'], ['engine-notes.txt', 'text', 'plan/module4-build'], ['.hidden-engine', 'dir', ''],
    ]);
  } finally { await t.close(); }
});

test('dir-find: what a search does not enter: dependency and version-control folders, links (nothing out of the allowed folders, nothing twice), and from the home folder the folders macOS asks about', async () => {
  const t = await start();
  try {
    const work = rel(t, await t.find(t.w('work'), 'engine'));
    assert.ok(!work.some((p) => p.includes('node_modules') || p.includes('.git/')), 'nothing under node_modules or .git');
    assert.ok(!work.some((p) => p.includes('engine-link-out') || p.includes('docs-link')), 'a link is not followed, and its name is not a result');
    assert.ok(!work.some((p) => p.startsWith('../')), 'nothing outside the home folder');
    const named = rel(t, await t.find(t.w('work', 'plan', 'module4-build'), 'node_modules'));
    assert.deepEqual(named, ['work/plan/module4-build/node_modules'], 'a skipped folder is still found by its name');
    const home = rel(t, await t.find(t.dirs.home, 'engine'));
    assert.ok(home.includes('work/plan/docs/engines'), 'the home folder is searched');
    assert.ok(!home.some((p) => p.startsWith('Library/') || p.startsWith('Documents/')), 'but not Library or Documents, which macOS keeps behind a permission dialog: ' + home.join(', '));
    assert.ok(rel(t, await t.find(t.dirs.home, 'documents')).includes('Documents'), 'they are found by their name');
    assert.deepEqual(rel(t, await t.find(t.w('Documents'), 'engine')), ['Documents/engine-doc'], 'a search that starts in Documents goes in');
    assert.deepEqual(rel(t, await t.find(t.w('Library'), 'engine')), ['Library/engine-lib']);
  } finally { await t.close(); }
});

test('dir-find: through a link to a folder the search is of the folder it points at, and a temp folder is searched like the home', async () => {
  const t = await start();
  try {
    const viaLink = await t.find(t.w('work', 'docs-link'), 'engine');
    assert.equal(viaLink.status, 200, viaLink.raw);
    assert.equal(viaLink.json.path, t.w('work', 'plan', 'docs'), 'the real path');
    assert.deepEqual(viaLink.json.results.map((e) => e.path), [t.w('work', 'plan', 'docs', 'engines'), t.w('work', 'plan', 'docs', 'Engine Room')]);
    const temp = await t.find(t.dirs.temp, 'engine');
    assert.equal(temp.status, 200, temp.raw);
    assert.deepEqual(temp.json.results.map((e) => [e.name, e.where]), [['engine-temp', 'proj']]);
    assert.equal(temp.json.shown, t.dirs.temp, 'a folder outside the home is shown by its whole path');
  } finally { await t.close(); }
});

test('dir-find: names only. A file that may hold secrets is found by its name as `secret`, nothing it holds is sent, and a file the reader could not read is found all the same', async () => {
  const t = await start();
  try {
    const build = t.w('work', 'plan', 'module4-build');
    fs.writeFileSync(path.join(build, 'id_rsa'), SECRET_TEXT);
    fs.writeFileSync(path.join(build, 'credentials.json'), SECRET_TEXT);
    fs.writeFileSync(path.join(build, 'plain-notes.txt'), 'notes\n');
    fs.chmodSync(path.join(build, 'plain-notes.txt'), 0o000);
    fs.chmodSync(path.join(build, 'id_rsa'), 0o000);
    const found = {};
    for (const q of ['.env', 'id_rsa', 'credentials', 'plain-notes']) {
      const r = await t.find(build, q);
      assert.equal(r.status, 200, r.raw);
      assert.equal(r.raw.includes('s3cr3t'), false, q + ': nothing a file holds is sent');
      for (const e of r.json.results) found[e.name] = e.kind;
    }
    assert.equal(found['.env'], 'secret');
    assert.equal(found.id_rsa, 'secret', 'found by its name though not even the owner may read it');
    assert.equal(found['credentials.json'], 'secret');
    assert.equal(found['plain-notes.txt'], 'text', 'a file nobody may read is found by its name: a search opens nothing');
    const ssh = await t.find(t.w('.ssh'), 'known');
    assert.deepEqual(ssh.json.results.map((e) => [e.name, e.kind]), [['known.hosts', 'secret']], 'every file in a folder the listing keeps unopened is secret');
    assert.equal(ssh.raw.includes('s3cr3t'), false);
    // The same kind the listing gives each of them.
    const list = await t.post('dir-list', { path: build });
    for (const name of ['.env', 'id_rsa', 'credentials.json', 'plain-notes.txt']) assert.equal(list.json.entries.find((e) => e.name === name).kind, found[name], name + ': the listing and the search say the same of it');
    // A result is opened as any file in a folder is: dir-open, which refuses to read a secret.
    const opened = await t.post('dir-open', { path: path.join(build, '.env') });
    assert.deepEqual([opened.json.kind, opened.json.why], ['note', 'secret']);
  } finally { await t.close(); }
});

test('dir-find: only a folder the listing could show, and only words to look for', async () => {
  const t = await start();
  try {
    const refused = [
      [await t.find(t.dirs.outside, 'engine'), 403, 'outside'],
      [await t.find(path.join(t.dirs.home, 'no-such-folder'), 'engine'), 404, 'gone'],
      [await t.find(t.w('top.md'), 'engine'), 404, 'gone'],
      [await t.find('work', 'engine'), 400, 'error'],
      [await t.find(t.w('work') + '\u0000x', 'engine'), 400, 'error'],
      [await t.find('/etc', 'engine'), 403, 'outside'],
      [await t.find(t.w('work'), ''), 400, 'bad_query'],
      [await t.find(t.w('work'), '    '), 400, 'bad_query'],
      [await t.find(t.w('work'), 'a b c d e f'), 400, 'bad_query'],
      [await t.find(t.w('work'), 'x'.repeat(81)), 400, 'bad_query'],
      [await t.find(t.w('work'), 7), 400, 'bad_query'],
      [await t.post('dir-find', { path: t.w('work') }), 400, 'bad_query'],
      [await t.post('dir-find', { q: 'engine' }), 400, 'error'],
      [await t.post('dir-find', { path: t.w('work'), q: 'engine', id: 'x' }), 400, 'error'],
    ];
    for (const [r, status, code] of refused) assert.deepEqual([r.status, r.json && r.json.code], [status, code], r.raw);
    assert.match((await t.find(t.w('work'), '')).json.message, /Type a name to look for/);
    // A link out of the allowed folders is no way to search outside them.
    const out = await t.find(t.w('work', 'engine-link-out'), 'engine');
    assert.equal(out.status, 403, 'the folder it leads to is outside');
    assert.equal(out.raw.includes('elsewhere'), false);
    // A long search is cut, not refused: 60 folders of one name.
    for (let i = 0; i < 60; i += 1) fs.mkdirSync(t.w('many', 'engine-' + String(i).padStart(2, '0')), { recursive: true });
    const many = await t.find(t.w('many'), 'engine');
    assert.equal(many.json.results.length, 50);
    assert.equal(many.json.truncated, true);
    assert.equal(many.json.results[0].name, 'engine-00');
  } finally { await t.close(); }
});

test('dir-find is a read: it changes nothing on disk and sends nothing to Herdr; and it is behind the same guard as every route: token, same origin, a JSON body, POST only', async () => {
  const t = await start();
  try {
    const before = fs.readdirSync(t.w('work', 'plan', 'module4-build')).sort();
    const route = '/api/transcript-reader/dir-find';
    const body = { path: t.w('work'), q: 'engine' };
    assert.equal((await t.post('dir-find', body)).status, 200);
    assert.deepEqual(fs.readdirSync(t.w('work', 'plan', 'module4-build')).sort(), before);
    assert.equal((await t.request({ method: 'POST', path: route, headers: { Origin: t.origin, 'Content-Type': 'application/json' }, body })).status, 403, 'no token');
    assert.equal((await t.request({ method: 'POST', path: route, headers: { Origin: t.origin, 'Content-Type': 'application/json', [TOKEN_HEADER]: 'f'.repeat(64) }, body })).status, 403, 'wrong token');
    assert.equal((await t.post('dir-find', body, { 'Sec-Fetch-Site': 'cross-site' })).status, 403, 'cross-site');
    assert.equal((await t.post('dir-find', body, { Origin: 'http://evil.example' })).status, 403, 'foreign origin');
    assert.equal((await t.post('dir-find', body, { Host: 'evil.example:80' })).status, 403, 'foreign host');
    assert.equal((await t.request({ method: 'POST', path: route, headers: { Origin: t.origin, [TOKEN_HEADER]: t.token, 'Content-Type': 'text/plain' }, body })).status, 415, 'not json');
    assert.equal((await t.request({ path: route, headers: { [TOKEN_HEADER]: t.token } })).status, 404, 'a GET');
  } finally { await t.close(); }
});

test('dir-find: at most a few searches at once (429 busy for the next, and the count comes back down when a search ends)', async () => {
  const none = await start({ maxFinds: 0 });
  try {
    const r = await none.find(none.w('work'), 'engine');
    assert.deepEqual([r.status, r.json.code], [429, 'busy']);
    assert.match(r.json.message, /already running/);
  } finally { await none.close(); }
  const one = await start({ maxFinds: 1 });
  try {
    for (let i = 0; i < 4; i += 1) assert.equal((await one.find(one.w('work'), 'engine')).status, 200, 'one after another, each is let through: a finished search gives its place back');
    assert.equal((await one.find(one.dirs.outside, 'engine')).status, 403);
    assert.equal((await one.find(one.w('work'), 'engine')).status, 200, 'and so does one that was refused');
    const all = await Promise.all(Array.from({ length: 6 }, () => one.find(one.w('work'), 'engine')));
    assert.ok(all.every((r) => r.status === 200 || r.status === 429), 'at once: answered or told to wait, never a failure');
    assert.ok(all.some((r) => r.status === 200));
    assert.equal((await one.find(one.w('work'), 'engine')).status, 200, 'and when they are done there is room again');
  } finally { await one.close(); }
});

// ----------------------------------------------------------------------------------------------------------------------------------------------------------------------- pinned folders


test('folder-pins: none to begin with; a folder is pinned by its real path and comes back with its name, how it is shown, and that it is there', async () => {
  const t = await start();
  try {
    const none = await t.get('folder-pins');
    assert.equal(none.status, 200, none.raw);
    assert.deepEqual(none.json, { status: 'ok', rev: 0, pins: [] });
    assert.equal(none.headers['cache-control'], 'no-store');
    const added = await t.pin(t.w('work', 'plan', 'docs'));
    assert.equal(added.status, 200, added.raw);
    assert.equal(added.json.rev, 1);
    assert.deepEqual(added.json.added, { path: t.w('work', 'plan', 'docs') });
    assert.deepEqual(added.json.pins.map(({ pinned, ...pin }) => pin), [{ path: t.w('work', 'plan', 'docs'), name: 'docs', shown: '~/work/plan/docs', state: 'ok' }]);
    assert.equal(typeof added.json.pins[0].pinned, 'number');
    assert.deepEqual((await t.get('folder-pins')).json.pins, added.json.pins, 'and a read says the same');
    // Pinned through a link: what is kept is the folder it points at.
    const viaLink = await t.pin(t.w('work', 'docs-link'));
    assert.equal(viaLink.status, 200);
    assert.equal(viaLink.json.rev, 1, 'the same folder: nothing changed');
    assert.equal(viaLink.json.added, undefined);
    // A temp folder, and the home folder itself.
    const temp = await t.pin(t.dirs.temp);
    assert.deepEqual(temp.json.pins.map((p) => [p.name, p.shown, p.state]), [['docs', '~/work/plan/docs', 'ok'], ['temp', t.dirs.temp, 'ok']], 'in the order they were pinned');
    const home = await t.pin(t.dirs.home);
    assert.deepEqual(home.json.pins[2].shown, '~');
  } finally { await t.close(); }
});

test('folder-pins: only a folder the listing could show can be pinned: outside the home and temp folders, a file, a folder that is not there, a path that is not absolute are all refused, and nothing is kept', async () => {
  const t = await start();
  try {
    const refused = [
      [await t.pin(t.dirs.outside), 403, 'outside'],
      [await t.pin('/etc'), 403, 'outside'],
      [await t.pin(t.w('work', 'engine-link-out')), 403, 'outside'],
      [await t.pin(t.w('top.md')), 404, 'gone'],
      [await t.pin(t.w('no-such-folder')), 404, 'gone'],
      [await t.pin('work/plan'), 400, 'error'],
      [await t.pin(t.w('work') + '\u0000'), 400, 'error'],
      [await t.pin(7), 400, 'error'],
      [await t.post('folder-pins', { op: 'add' }), 400, 'error'],
      [await t.post('folder-pins', { op: 'add', path: t.w('work'), extra: 1 }), 400, 'error'],
      [await t.post('folder-pins', { op: 'rename', path: t.w('work') }), 400, 'error'],
      [await t.post('folder-pins', {}), 400, 'error'],
      [await t.post('folder-pins', []), 400, 'error'],
    ];
    for (const [r, status, code] of refused) assert.deepEqual([r.status, r.json && r.json.code], [status, code], r.raw);
    assert.deepEqual((await t.get('folder-pins')).json.pins, []);
    assert.equal(fs.existsSync(path.join(t.outDir, 'folder-pins.json')), false, 'a refused change writes nothing');
  } finally { await t.close(); }
});

test('folder-pins: a pinned folder that is gone says so, one that became a file or leads outside says it is blocked, and any of them can be removed', async () => {
  const t = await start();
  try {
    const gone = t.w('lost', 'folder'), file = t.w('lost', 'turned-file'), moved = t.w('lost', 'moved'), shut = t.w('lost', 'shut', 'inner');
    for (const dir of [gone, file, moved, shut]) fs.mkdirSync(dir, { recursive: true });
    for (const dir of [t.w('work'), gone, file, moved, shut]) await t.pin(dir);
    const states = async () => Object.fromEntries((await t.get('folder-pins')).json.pins.map((p) => [p.name, p.state]));
    assert.deepEqual(await states(), { work: 'ok', folder: 'ok', 'turned-file': 'ok', moved: 'ok', inner: 'ok' });
    fs.rmdirSync(gone);
    fs.rmdirSync(file); fs.writeFileSync(file, 'now a file\n');
    fs.rmdirSync(moved); fs.symlinkSync(t.dirs.outside, moved);
    fs.chmodSync(t.w('lost', 'shut'), 0o000);
    try {
      assert.deepEqual(await states(), { work: 'ok', folder: 'gone', 'turned-file': 'gone', moved: 'blocked', inner: 'blocked' });
    } finally { fs.chmodSync(t.w('lost', 'shut'), 0o700); }
    const list = (await t.get('folder-pins')).json.pins;
    assert.equal(list.find((p) => p.name === 'folder').shown, '~/lost/folder', 'a gone folder still says where it was');
    // Each can be removed, there or not.
    for (const dir of [gone, file, moved]) {
      const r = await t.unpin(dir);
      assert.equal(r.status, 200, r.raw);
      assert.deepEqual(r.json.removed, { path: dir });
    }
    assert.deepEqual((await t.get('folder-pins')).json.pins.map((p) => p.name), ['work', 'inner']);
    const again = await t.unpin(gone);
    assert.equal(again.status, 200, 'a folder not pinned is not an error');
    assert.equal(again.json.removed, undefined);
    assert.equal((await t.unpin('/never/pinned')).status, 200);
    assert.equal((await t.post('folder-pins', { op: 'remove', path: 'relative' })).status, 400);
    assert.equal((await t.post('folder-pins', { op: 'remove' })).status, 400);
  } finally { await t.close(); }
});

test('folder-pins: kept in out/ in an owner-only file, the same list after a restart and for another page, and at most twenty', async () => {
  const t = await start();
  let again;
  try {
    const file = path.join(t.outDir, 'folder-pins.json');
    await t.pin(t.w('work'));
    assert.equal(fs.statSync(file).mode & 0o777, 0o600);
    assert.equal(fs.statSync(t.outDir).mode & 0o777, 0o700);
    assert.deepEqual(JSON.parse(fs.readFileSync(file, 'utf8')).pins.map((p) => p.path), [t.w('work')]);
    again = await start({ base: t.base, outDir: t.outDir });
    assert.deepEqual((await again.get('folder-pins')).json.pins.map((p) => p.path), [t.w('work')], 'a restarted reader has them');
    assert.equal((await again.get('folder-pins')).json.rev, 1);
    // Twenty is the most.
    for (let i = 0; i < 19; i += 1) { fs.mkdirSync(t.w('many', 'f' + i), { recursive: true }); assert.equal((await again.pin(t.w('many', 'f' + i))).status, 200); }
    fs.mkdirSync(t.w('many', 'one-more'), { recursive: true });
    const full = await again.pin(t.w('many', 'one-more'));
    assert.deepEqual([full.status, full.json.code], [409, 'too_many'], full.raw);
    assert.match(full.json.message, /20 folders are pinned already/);
    assert.equal((await t.get('folder-pins')).json.pins.length, 20, 'and the first reader sees the same twenty');
    assert.equal((await again.pin(t.w('work'))).status, 200, 'pinning one already there is not one more');
    assert.equal((await again.unpin(t.w('many', 'f0'))).status, 200);
    assert.equal((await again.pin(t.w('many', 'one-more'))).status, 200, 'room made is room');
  } finally { if (again) await again.close(); await t.close(); }
});

test('folder-pins: behind the same guard as every route: token, same origin, a JSON body for a change', async () => {
  const t = await start();
  try {
    const route = '/api/transcript-reader/folder-pins';
    const body = { op: 'add', path: t.w('work') };
    assert.equal((await t.request({ path: route })).status, 403, 'a read with no token');
    assert.equal((await t.request({ path: route, headers: { [TOKEN_HEADER]: 'f'.repeat(64) } })).status, 403, 'a read with the wrong token');
    assert.equal((await t.get('folder-pins', { 'Sec-Fetch-Site': 'cross-site' })).status, 403, 'a read cross-site');
    assert.equal((await t.get('folder-pins', { Host: 'evil.example:80' })).status, 403, 'a read for a foreign host');
    assert.equal((await t.request({ method: 'POST', path: route, headers: { Origin: t.origin, 'Content-Type': 'application/json' }, body })).status, 403, 'no token');
    assert.equal((await t.request({ method: 'POST', path: route, headers: { Origin: t.origin, 'Content-Type': 'application/json', [TOKEN_HEADER]: 'f'.repeat(64) }, body })).status, 403, 'wrong token');
    assert.equal((await t.post('folder-pins', body, { 'Sec-Fetch-Site': 'cross-site' })).status, 403, 'cross-site');
    assert.equal((await t.post('folder-pins', body, { Origin: 'http://evil.example' })).status, 403, 'foreign origin');
    assert.equal((await t.post('folder-pins', body, { Host: 'evil.example:80' })).status, 403, 'foreign host');
    assert.equal((await t.request({ method: 'POST', path: route, headers: { Origin: t.origin, [TOKEN_HEADER]: t.token, 'Content-Type': 'text/plain' }, body })).status, 415, 'not json');
    assert.equal((await t.request({ method: 'DELETE', path: route, headers: { [TOKEN_HEADER]: t.token } })).status, 405, 'no other verb');
    assert.deepEqual((await t.get('folder-pins')).json.pins, [], 'none of the refused changes was made');
    assert.deepEqual(Object.keys((await t.get('folder-pins')).headers).filter((name) => name.startsWith('access-control')), [], 'no CORS header');
  } finally { await t.close(); }
});

test('pinning writes nothing in the folder and reads nothing from it; and a pin is not a way to open anything: a pinned folder is listed by dir-list like any other, secrets still unopened', async () => {
  const t = await start();
  try {
    const build = t.w('work', 'plan', 'module4-build');
    const before = fs.readdirSync(build).sort();
    await t.pin(build);
    assert.deepEqual(fs.readdirSync(build).sort(), before);
    const listed = await t.post('dir-list', { path: (await t.get('folder-pins')).json.pins[0].path });
    assert.equal(listed.status, 200);
    assert.equal(listed.json.entries.find((e) => e.name === '.env').kind, 'secret');
    const listing = JSON.stringify((await t.get('folder-pins')).json);
    assert.equal(listing.includes('s3cr3t'), false);
    assert.deepEqual(Object.keys((await t.get('folder-pins')).json.pins[0]).sort(), ['name', 'path', 'pinned', 'shown', 'state'], 'a pin is a path, its name, how it is shown, when it was made and whether it is there');
  } finally { await t.close(); }
});
