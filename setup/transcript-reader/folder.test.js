'use strict';

// Tests for browsing a folder in the Documents view (api.js: dir-list, dir-open and text-open, and the open routes taking what dir-open registered). The rules for what a file is and which files
// may hold secrets are doctypes.test.js's; here is what the routes do with them. Run from the repo root:
//   node --test setup/transcript-reader/folder.test.js
// Everything is temporary files: a fake home folder and temp folder (the only places a file may be shown from), a folder outside both, and an out/ folder with no listing at all (so
// nothing opens by the build's list: what opens here opens because a person chose it in a folder). No real session, pane or page is read, and Herdr is never asked.

const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('crypto');
const fs = require('fs');
const http = require('http');
const os = require('os');
const path = require('path');
const { create, TOKEN_HEADER } = require('./api');

const PNG = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==', 'base64');
const idOf = (real) => crypto.createHash('sha1').update(real).digest('hex').slice(0, 10);

async function start() {
  const base = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'reader-folder-')));
  const dirs = { home: path.join(base, 'home'), temp: path.join(base, 'temp'), outside: path.join(base, 'outside'), repo: path.join(base, 'repo') };
  for (const dir of Object.values(dirs)) fs.mkdirSync(dir, { recursive: true });
  const outDir = path.join(dirs.repo, 'setup', 'transcript-reader', 'out');
  fs.mkdirSync(outDir, { recursive: true });
  // ~/work/plan/module4-build/ has the files; ~/work/plan/ and ~/work/ have folders and files of their own.
  const build = path.join(dirs.home, 'work', 'plan', 'module4-build');
  fs.mkdirSync(path.join(build, 'tickets'), { recursive: true });
  fs.mkdirSync(path.join(build, 'prototype'), { recursive: true });
  fs.mkdirSync(path.join(build, '.git'), { recursive: true });
  fs.writeFileSync(path.join(build, 'MAP.md'), '# Map\n\nThe module 4 build.\n');
  fs.writeFileSync(path.join(build, 'sketch.html'), '<!doctype html><title>sketch</title>');
  fs.writeFileSync(path.join(build, 'screen.png'), PNG);
  fs.writeFileSync(path.join(build, 'notes.txt'), 'not a file the reader opens');
  fs.writeFileSync(path.join(build, 'data.json'), '{}');
  fs.writeFileSync(path.join(build, '.dotfile.md'), '# hidden file');
  fs.writeFileSync(path.join(build, '.git', 'config.md'), '# in a hidden folder');
  fs.writeFileSync(path.join(build, 'tickets', 'T-1.md'), '# T-1\n');
  fs.writeFileSync(path.join(build, 'prototype', 'index.html'), '<!doctype html>');
  fs.writeFileSync(path.join(dirs.home, 'work', 'plan', 'PLAN.md'), '# Plan\n');
  fs.writeFileSync(path.join(dirs.home, 'top.md'), '# top\n');
  fs.mkdirSync(path.join(dirs.home, '.ssh'), { recursive: true });
  fs.writeFileSync(path.join(dirs.home, '.ssh', 'notes.md'), '# hidden\n');
  fs.writeFileSync(path.join(dirs.outside, 'elsewhere.md'), '# outside\n');
  fs.writeFileSync(path.join(dirs.temp, 'scratch.md'), '# temp\n');
  let clock = Date.now();
  let api;
  const server = http.createServer((req, res) => { if (!api.handle(req, res)) { res.writeHead(404); res.end('not here'); } });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const port = server.address().port;
  api = create({ root: dirs.repo, port, outDir, homeDir: dirs.home, tempRoots: [dirs.temp], now: () => clock, claudeSessionsDir: path.join(base, 'sessions'), pinsFile: path.join(base, 'pins.json') });
  const host = 'localhost:' + port;
  const origin = 'http://' + host;
  const request = ({ method = 'GET', path: urlPath, headers = {}, body }) => new Promise((resolve, reject) => {
    const payload = body === undefined ? undefined : JSON.stringify(body);
    const req = http.request({ agent: false, host: '127.0.0.1', port, method, path: urlPath, headers: { Host: host, ...headers, ...(payload !== undefined ? { 'Content-Length': Buffer.byteLength(payload) } : {}) } }, (res) => {
      const chunks = [];
      res.on('data', (chunk) => chunks.push(chunk));
      res.on('end', () => { const bytes = Buffer.concat(chunks); let json = null; try { json = JSON.parse(bytes.toString('utf8')); } catch { /* not json */ } resolve({ status: res.statusCode, headers: res.headers, bytes, raw: bytes.toString('utf8'), json }); });
    });
    req.on('error', reject);
    if (payload !== undefined) req.write(payload);
    req.end();
  });
  fs.writeFileSync(path.join(outDir, 'prototype.html'), `<!doctype html><head><meta name="reader-token" content="__READER_TOKEN__"></head>`);
  const page = await request({ path: '/setup/transcript-reader/out/prototype.html', headers: { 'Sec-Fetch-Site': 'none', 'Sec-Fetch-Mode': 'navigate', 'Sec-Fetch-Dest': 'document' } });
  const token = page.raw.match(/content="([0-9a-f]{64})"/)[1];
  const post = (command, body, headers = {}) => request({ method: 'POST', path: '/api/transcript-reader/' + command, headers: { Origin: origin, 'Content-Type': 'application/json', [TOKEN_HEADER]: token, ...headers }, body });
  const list = (p, headers) => post('dir-list', { path: p }, headers);
  const choose = (p, headers) => post('dir-open', { path: p }, headers);
  return {
    base, dirs, build, outDir, request, token, post, list, choose, origin, host, port, api, clock: { tick: (ms) => { clock += ms; } },
    close: () => new Promise((resolve) => server.close(() => { api.close(); fs.rmSync(base, { recursive: true, force: true }); resolve(); })),
  };
}

const names = (r) => r.json.entries.map((e) => e.name);

test('dir-list: a folder is its folders first and every file in it, each by name and kind, with where it is and the folder above it', async () => {
  const t = await start();
  try {
    const r = await t.list(t.build);
    assert.equal(r.status, 200, r.raw);
    assert.deepEqual(r.json.entries.map((e) => [e.name, e.kind]), [['.git', 'dir'], ['prototype', 'dir'], ['tickets', 'dir'], ['.dotfile.md', 'md'], ['data.json', 'code'], ['MAP.md', 'md'], ['notes.txt', 'text'], ['screen.png', 'image'], ['sketch.html', 'html']]);
    assert.equal(r.json.path, t.build);
    assert.equal(r.json.shown, '~/work/plan/module4-build');
    assert.equal(r.json.name, 'module4-build');
    assert.equal(r.json.parent, path.join(t.dirs.home, 'work', 'plan'));
    assert.equal(r.json.parent_name, 'plan');
    assert.equal(r.json.truncated, false);
    const map = r.json.entries.find((e) => e.name === 'MAP.md');
    assert.equal(map.size, Buffer.byteLength('# Map\n\nThe module 4 build.\n'));
    assert.ok(Math.abs(map.mtime - fs.statSync(path.join(t.build, 'MAP.md')).mtimeMs / 1000) < 0.001);
    assert.equal(r.headers['cache-control'], 'no-store');
    assert.deepEqual(Object.keys(r.headers).filter((name) => name.startsWith('access-control')), []);
  } finally { await t.close(); }
});

test('dir-list: dot names are listed and entered like any other (.claude, .treehouse, .git, a dot file), and so is every other kind of file', async () => {
  const t = await start();
  try {
    const r = await t.list(t.build);
    for (const listed of ['notes.txt', 'data.json']) assert.equal(names(r).includes(listed), true, listed + ' is listed: no kind of file is left out');
    assert.deepEqual(r.json.entries.filter((e) => e.name.startsWith('.')).map((e) => [e.name, e.kind]), [['.git', 'dir'], ['.dotfile.md', 'md']]);
    const inside = await t.list(path.join(t.build, '.git'));
    assert.equal(inside.status, 200, inside.raw);
    assert.deepEqual(names(inside), ['config.md']);
    assert.equal(inside.json.shown, '~/work/plan/module4-build/.git');
    assert.equal(inside.json.parent, t.build, 'and the way up from a dot folder is the folder it is in');
    const dotHome = await t.list(path.join(t.dirs.home, '.ssh'));
    assert.equal(dotHome.status, 200);
    assert.deepEqual(names(dotHome), ['notes.md']);
    const top = await t.list(t.dirs.home);
    assert.deepEqual(top.json.entries.map((e) => [e.name, e.kind]), [['.ssh', 'dir'], ['work', 'dir'], ['top.md', 'md']]);
    assert.deepEqual(dotHome.json.entries.map((e) => [e.name, e.kind]), [['notes.md', 'secret']], 'a file under ~/.ssh is listed, as one that may hold secrets');
    // The limits are the same ones: a dot folder outside the home and temp folders is as outside as any other.
    fs.mkdirSync(path.join(t.dirs.outside, '.cache'));
    assert.equal((await t.list(path.join(t.dirs.outside, '.cache'))).status, 403);
  } finally { await t.close(); }
});

test('dir-list: the top of the home folder (or of a temp folder) has nothing above it to go up to', async () => {
  const t = await start();
  try {
    const home = await t.list(t.dirs.home);
    assert.equal(home.json.parent, null);
    assert.equal(home.json.parent_name, null);
    assert.equal(home.json.shown, '~');
    const temp = await t.list(t.dirs.temp);
    assert.equal(temp.json.parent, null);
    assert.deepEqual(names(temp), ['scratch.md']);
    const down = await t.list(path.join(t.dirs.home, 'work'));
    assert.equal(down.json.parent, t.dirs.home);
    assert.equal(down.json.parent_name, path.basename(t.dirs.home));
  } finally { await t.close(); }
});

test('dir-list: only a folder under the home or a temp folder, after links are followed; a link that leads out is not listed', async () => {
  const t = await start();
  try {
    assert.equal((await t.list(t.dirs.outside)).status, 403, 'outside');
    assert.equal((await t.list(path.join(t.dirs.home, '..'))).status, 403, 'the folder above the home');
    assert.equal((await t.list('/')).status, 403);
    fs.symlinkSync(t.dirs.outside, path.join(t.build, 'out-link'));
    fs.symlinkSync(path.join(t.dirs.outside, 'elsewhere.md'), path.join(t.build, 'out-file.md'));
    fs.symlinkSync(path.join(t.build, 'tickets'), path.join(t.build, 'in-link'));
    fs.symlinkSync(path.join(t.dirs.home, '.ssh'), path.join(t.build, 'to-dot'));
    const r = await t.list(t.build);
    assert.equal(names(r).includes('out-link'), false, 'a folder link out of the allowed folders');
    assert.equal(names(r).includes('out-file.md'), false, 'a file link out');
    assert.ok(names(r).includes('in-link'), 'a link that stays inside is a folder like any other');
    assert.ok(names(r).includes('to-dot'), 'and so is one that leads to a dot folder inside the home');
    const viaLink = await t.list(path.join(t.build, 'out-link'));
    assert.equal(viaLink.status, 403, 'asking for the link itself');
  } finally { await t.close(); }
});

test('dir-list: what is not a folder, or not there, is gone, and a request names nothing but a path', async () => {
  const t = await start();
  try {
    assert.equal((await t.list(path.join(t.build, 'MAP.md'))).status, 404, 'a file');
    assert.equal((await t.list(path.join(t.build, 'nowhere'))).status, 404);
    for (const bad of ['relative/path', '', 7, null, ['/'], { path: '/' }, '/x\u0000y', '/' + 'a'.repeat(3000)]) {
      const r = await t.list(bad);
      assert.ok([400, 403, 404].includes(r.status), JSON.stringify(bad).slice(0, 40) + ' -> ' + r.status);
    }
    const extra = await t.post('dir-list', { path: t.build, id: 'x' });
    assert.equal(extra.status, 400);
  } finally { await t.close(); }
});

test('dir-list: a long folder is cut at 400 entries and says so', async () => {
  const t = await start();
  try {
    const many = path.join(t.dirs.home, 'many');
    fs.mkdirSync(many);
    for (let n = 0; n < 450; n++) fs.writeFileSync(path.join(many, `note-${String(n).padStart(3, '0')}.md`), '# n\n');
    const r = await t.list(many);
    assert.equal(r.json.entries.length, 400);
    assert.equal(r.json.truncated, true);
    assert.equal(r.json.entries[0].name, 'note-000.md');
    assert.equal(r.json.entries[399].name, 'note-399.md');
  } finally { await t.close(); }
});

test('dir-list: a link is judged by what it points at, as dir-open judges it, not by its own name', async () => {
  const t = await start();
  try {
    fs.symlinkSync(path.join(t.build, 'data.json'), path.join(t.build, 'fake.md'));         // looks like markdown, is JSON
    fs.symlinkSync(path.join(t.build, 'MAP.md'), path.join(t.build, 'shortcut'));           // has no extension, is markdown
    const r = await t.list(t.build);
    assert.equal(r.json.entries.find((e) => e.name === 'fake.md').kind, 'code', 'a link named .md to a JSON file is the JSON file');
    assert.equal(r.json.entries.find((e) => e.name === 'shortcut').kind, 'md');
    const opened = await t.choose(path.join(t.build, 'shortcut'));
    assert.equal(opened.status, 200, opened.raw);
    assert.equal(opened.json.path, path.join(t.build, 'MAP.md'), 'the file it points at');
    const fake = await t.choose(path.join(t.build, 'fake.md'));
    assert.deepEqual([fake.json.kind, fake.json.lang, fake.json.path], ['code', 'json', path.join(t.build, 'data.json')], 'and opens as that file');
  } finally { await t.close(); }
});

test('dir-list: a folder of hundreds of folders still shows files, and one too big to scan is cut by name, the same way each time', async () => {
  const t = await start();
  try {
    const many = path.join(t.dirs.home, 'crowded');
    fs.mkdirSync(many);
    for (let n = 0; n < 450; n++) fs.mkdirSync(path.join(many, `d-${String(n).padStart(3, '0')}`));
    for (let n = 0; n < 200; n++) fs.writeFileSync(path.join(many, `f-${String(n).padStart(3, '0')}.md`), '#\n');
    const r = await t.list(many);
    assert.equal(r.json.entries.length, 400);
    assert.equal(r.json.entries.filter((e) => e.kind === 'dir').length, 300, 'folders first, but not all the room');
    assert.equal(r.json.entries.filter((e) => e.kind === 'md').length, 100, 'the rest is files');
    assert.equal(r.json.truncated, true);
    const huge = path.join(t.dirs.home, 'huge');
    fs.mkdirSync(huge);
    for (let n = 0; n < 3100; n++) fs.writeFileSync(path.join(huge, `n-${String(n).padStart(4, '0')}.md`), '');
    const first = await t.list(huge), again = await t.list(huge);
    assert.equal(first.json.truncated, true);
    assert.deepEqual(names(first), names(again));
    assert.equal(names(first)[0], 'n-0000.md');
  } finally { await t.close(); }
});

test('dir-list: a folder the computer does not let the reader into says so, and is not called gone', { skip: process.getuid && process.getuid() === 0 ? 'root can read anything' : false }, async () => {
  const t = await start();
  try {
    const locked = path.join(t.dirs.home, 'locked');
    fs.mkdirSync(locked);
    fs.chmodSync(locked, 0o000);
    try {
      const r = await t.list(locked);
      assert.equal(r.status, 403);
      assert.equal(r.json.code, 'denied');
      assert.match(r.json.message, /does not let the reader into that folder/);
    } finally { fs.chmodSync(locked, 0o755); }
  } finally { await t.close(); }
});

test('dir-list: names sort the way a person reads them (numbers by value, any case), folders before files', async () => {
  const t = await start();
  try {
    const dir = path.join(t.dirs.home, 'sorted');
    fs.mkdirSync(path.join(dir, 'b-folder'), { recursive: true });
    fs.mkdirSync(path.join(dir, 'A-folder'));
    for (const name of ['10-ten.md', '2-two.md', 'Zeta.md', 'alpha.md']) fs.writeFileSync(path.join(dir, name), '#\n');
    assert.deepEqual(names(await t.list(dir)), ['A-folder', 'b-folder', '2-two.md', '10-ten.md', 'alpha.md', 'Zeta.md']);
  } finally { await t.close(); }
});

test('dir-list and dir-open: behind the same guard as every route: token, same origin, a JSON body, POST only', async () => {
  const t = await start();
  try {
    for (const command of ['dir-list', 'dir-open']) {
      const route = '/api/transcript-reader/' + command;
      const body = { path: t.build };
      assert.equal((await t.request({ method: 'POST', path: route, headers: { Origin: t.origin, 'Content-Type': 'application/json' }, body })).status, 403, command + ' no token');
      assert.equal((await t.request({ method: 'POST', path: route, headers: { Origin: t.origin, 'Content-Type': 'application/json', [TOKEN_HEADER]: 'f'.repeat(64) }, body })).status, 403, command + ' wrong token');
      assert.equal((await t.post(command, body, { 'Sec-Fetch-Site': 'cross-site' })).status, 403, command + ' cross-site');
      assert.equal((await t.post(command, body, { Origin: 'http://evil.example' })).status, 403, command + ' foreign origin');
      assert.equal((await t.post(command, body, { Host: 'evil.example:80' })).status, 403, command + ' foreign host');
      assert.equal((await t.request({ method: 'POST', path: route, headers: { Origin: t.origin, [TOKEN_HEADER]: t.token, 'Content-Type': 'text/plain' }, body })).status, 415, command + ' not json');
      assert.equal((await t.request({ path: route, headers: { [TOKEN_HEADER]: t.token } })).status, 404, command + ' a GET');
    }
  } finally { await t.close(); }
});

test('dir-open: a file in a folder is given the id the build gives the same path, and html-open, image-open and md-open open it as they open a listed one', async () => {
  const t = await start();
  try {
    const md = await t.choose(path.join(t.build, 'MAP.md'));
    assert.equal(md.status, 200, md.raw);
    assert.equal(md.json.id, idOf(path.join(t.build, 'MAP.md')));
    assert.match(md.json.id, /^[0-9a-f]{10}$/);
    assert.deepEqual({ name: md.json.name, path: md.json.path, dir: md.json.dir, kind: md.json.kind }, { name: 'MAP.md', path: path.join(t.build, 'MAP.md'), dir: '~/work/plan/module4-build', kind: 'md' });
    const text = await t.post('md-open', { id: md.json.id });
    assert.equal(text.status, 200, text.raw);
    assert.equal(text.json.text, '# Map\n\nThe module 4 build.\n');
    const html = await t.choose(path.join(t.build, 'sketch.html'));
    assert.equal(html.json.kind, 'html');
    const shown = await t.post('html-open', { id: html.json.id });
    assert.equal(shown.status, 200, shown.raw);
    assert.match(shown.json.url, /^\/api\/transcript-reader\/html\/[A-Za-z0-9_-]{22}\/sketch\.html$/);
    const image = await t.choose(path.join(t.build, 'screen.png'));
    assert.equal(image.json.kind, 'image');
    assert.equal((await t.post('image-open', { id: image.json.id })).status, 200);
    const top = await t.choose(path.join(t.dirs.home, 'top.md'));
    assert.equal(top.json.dir, '~/.', 'a file in the home itself is shown as the build shows it');
  } finally { await t.close(); }
});

test('dir-open: an id nobody chose or listed opens nothing, and an id opens only as the kind of file it is', async () => {
  const t = await start();
  try {
    const guess = idOf(path.join(t.build, 'MAP.md'));
    assert.equal((await t.post('md-open', { id: guess })).status, 404, 'the same ten letters, before anyone chose the file');
    const md = await t.choose(path.join(t.build, 'MAP.md'));
    assert.equal((await t.post('md-open', { id: md.json.id })).status, 200);
    const wrong = await t.post('html-open', { id: md.json.id });
    assert.equal(wrong.status, 404);
    assert.equal(wrong.json.code, 'not_html');
    assert.equal((await t.post('image-open', { id: md.json.id })).json.code, 'not_image');
  } finally { await t.close(); }
});

test('dir-open: a file there now, under the home or a temp folder (a dot name is fine), of any kind: Markdown, HTML and pictures as before, the rest by what they hold', async () => {
  const t = await start();
  try {
    assert.equal((await t.choose(path.join(t.build, 'notes.txt'))).json.kind, 'text');
    assert.equal((await t.choose(path.join(t.build, 'data.json'))).json.kind, 'code');
    assert.equal((await t.choose(path.join(t.build, 'nowhere.md'))).status, 404);
    assert.equal((await t.choose(t.build)).status, 404, 'a folder is not a file');
    assert.equal((await t.choose(path.join(t.dirs.outside, 'elsewhere.md'))).status, 403, 'outside');
    for (const dotted of [path.join(t.build, '.dotfile.md'), path.join(t.build, '.git', 'config.md'), path.join(t.dirs.home, '.ssh', 'notes.md')]) {
      const r = await t.choose(dotted);
      assert.equal(r.status, 200, dotted + ' ' + r.raw);
      assert.equal(r.json.path, dotted);
      if (dotted.includes('.ssh')) assert.deepEqual([r.json.kind, r.json.why], ['note', 'secret'], 'a file under ~/.ssh is chosen and is not shown');
      else assert.equal((await t.post('md-open', { id: r.json.id })).status, 200, 'and it opens: a dot name is a name like any other');
    }
    assert.equal((await t.choose(path.join(t.dirs.outside, 'elsewhere.md'))).status, 403, 'outside is still outside');
    assert.equal((await t.choose(path.join(t.dirs.temp, 'scratch.md'))).status, 200, 'a temp folder');
    fs.writeFileSync(path.join(t.build, 'huge.md'), 'x'.repeat(512 * 1024 + 1));
    const big = await t.choose(path.join(t.build, 'huge.md'));
    assert.equal(big.status, 200, 'a Markdown file over what the page renders (512 KB) is shown as plain text, up to the text limit');
    assert.deepEqual([big.json.kind, big.json.size], ['text', 512 * 1024 + 1]);
    assert.equal((await t.post('md-open', { id: big.json.id })).status, 413, 'and md-open still refuses it');
    fs.symlinkSync(path.join(t.dirs.outside, 'elsewhere.md'), path.join(t.build, 'link-out.md'));
    assert.equal((await t.choose(path.join(t.build, 'link-out.md'))).status, 403, 'a link out of the allowed folders');
    assert.equal((await t.post('dir-open', { path: path.join(t.build, 'MAP.md'), kind: 'md' })).status, 400, 'nothing but a path');
  } finally { await t.close(); }
});

test('dir-open: a page chosen in a dot folder is shown like any page: the file itself, and what is beside it as before (nothing of a dot name beside it)', async () => {
  const t = await start();
  try {
    const dot = path.join(t.dirs.home, '.treehouse', 'task-1');
    fs.mkdirSync(path.join(dot, 'img'), { recursive: true });
    fs.mkdirSync(path.join(dot, '.private'), { recursive: true });
    fs.writeFileSync(path.join(dot, 'report.html'), '<!doctype html><title>report</title><img src="img/dot.png">');
    fs.writeFileSync(path.join(dot, 'img', 'dot.png'), PNG);
    fs.writeFileSync(path.join(dot, '.private', 'dot.png'), PNG);
    const listed = await t.list(dot);
    assert.deepEqual(names(listed), ['.private', 'img', 'report.html']);
    const chosen = await t.choose(path.join(dot, 'report.html'));
    assert.equal(chosen.status, 200, chosen.raw);
    const shown = await t.post('html-open', { id: chosen.json.id });
    assert.equal(shown.status, 200, shown.raw);
    const frame = (p) => t.request({ path: p, headers: { 'Sec-Fetch-Site': 'cross-site', 'Sec-Fetch-Mode': 'no-cors', 'Sec-Fetch-Dest': 'iframe' } });
    const page = await frame(shown.json.url);
    assert.equal(page.status, 200);
    assert.match(page.raw, /<title>report<\/title>/);
    const base = shown.json.url.slice(0, shown.json.url.lastIndexOf('/') + 1);
    assert.equal((await frame(base + 'img/dot.png')).status, 200, 'a picture beside it, in a folder with a plain name');
    assert.equal((await frame(base + '.private/dot.png')).status, 404, 'what the viewer never served beside a page, it still does not: a dot name below the page\'s folder');
  } finally { await t.close(); }
});

test('dir-open: a file replaced by a link out of the allowed folders after it was chosen is not opened', async () => {
  const t = await start();
  try {
    const file = path.join(t.build, 'MAP.md');
    const chosen = await t.choose(file);
    assert.equal((await t.post('md-open', { id: chosen.json.id })).status, 200);
    fs.rmSync(file);
    fs.symlinkSync(path.join(t.dirs.outside, 'elsewhere.md'), file);
    const after = await t.post('md-open', { id: chosen.json.id });
    assert.equal(after.status, 403);
    assert.equal(after.json.code, 'outside');
  } finally { await t.close(); }
});

test('dir-open: the registered ids are kept for a while and the oldest give way beyond 500', async () => {
  const t = await start();
  try {
    const dir = path.join(t.dirs.home, 'registry');
    fs.mkdirSync(dir);
    const first = path.join(dir, 'first.md');
    fs.writeFileSync(first, '# first\n');
    const a = await t.choose(first);
    for (let n = 0; n < 500; n++) {
      const file = path.join(dir, `f-${n}.md`);
      fs.writeFileSync(file, '# f\n');
      assert.equal((await t.choose(file)).status, 200);
    }
    assert.equal((await t.post('md-open', { id: a.json.id })).status, 404, 'the first is the oldest and gave way');
    assert.equal((await t.post('md-open', { id: idOf(path.join(dir, 'f-499.md')) })).status, 200, 'the newest is there');
  } finally { await t.close(); }
});

test('dir-list is a read: it changes nothing on disk and sends nothing to Herdr', async () => {
  const t = await start();
  try {
    const before = fs.readdirSync(t.build).sort().join();
    await t.list(t.build);
    await t.choose(path.join(t.build, 'MAP.md'));
    assert.equal(fs.readdirSync(t.build).sort().join(), before);
    assert.equal(fs.readFileSync(path.join(t.build, 'MAP.md'), 'utf8'), '# Map\n\nThe module 4 build.\n');
  } finally { await t.close(); }
});

// ------------------------------------------------------------------------------------------------------------------------------------ every file, code and text (2026-12-03)
// Files > Folder lists every file; a file opens by what it holds. The rules themselves (names, languages, secrets, text by content) are doctypes.test.js's.

const KINDS = {
  'run.py': 'code', 'app.tsx': 'code', 'Makefile': 'code', 'Dockerfile': 'code', 'config.toml': 'code',
  'readme.txt': 'text', 'server.log': 'text', 'rows.csv': 'text', '.gitignore': 'text', 'LICENSE': 'text', '.env.example': 'text',
  'photo.heic': 'binary', 'archive.zip': 'binary',
  '.env': 'secret', '.env.local': 'secret', 'server.pem': 'secret', 'id_rsa': 'secret', 'credentials.json': 'secret',
};

function everyKind(dir) {
  fs.mkdirSync(dir, { recursive: true });
  for (const name of Object.keys(KINDS)) fs.writeFileSync(path.join(dir, name), name.startsWith('.env') || name === 'id_rsa' ? 'TOKEN=not-a-real-secret\n' : 'x = 1\n');
}

test('dir-list: every file in the folder is listed with the same row (name, kind, size, changed time), none left out, dot names too', async () => {
  const t = await start();
  try {
    const dir = path.join(t.dirs.home, 'all');
    everyKind(dir);
    const r = await t.list(dir);
    assert.equal(r.status, 200, r.raw);
    assert.deepEqual(Object.fromEntries(r.json.entries.map((e) => [e.name, e.kind])), KINDS);
    for (const e of r.json.entries) {
      assert.deepEqual(Object.keys(e).sort(), ['kind', 'mtime', 'name', 'size'], 'the same row shape as ever: ' + e.name);
      assert.equal(e.size, fs.statSync(path.join(dir, e.name)).size);
    }
    assert.equal(r.json.truncated, false);
    // A file with no read permission is still listed (it is only judged when opened), and a file the page could never show is a row like any other.
    assert.equal(names(r).includes('photo.heic'), true);
  } finally { await t.close(); }
});

test('dir-list: the same 400-entry cap, with files of every kind counted, and the same folders-first order', async () => {
  const t = await start();
  try {
    const many = path.join(t.dirs.home, 'many-kinds');
    fs.mkdirSync(many);
    for (let n = 0; n < 150; n++) fs.writeFileSync(path.join(many, `a-${String(n).padStart(3, '0')}.py`), 'pass\n');
    for (let n = 0; n < 150; n++) fs.writeFileSync(path.join(many, `b-${String(n).padStart(3, '0')}.txt`), 'x\n');
    for (let n = 0; n < 150; n++) fs.writeFileSync(path.join(many, `c-${String(n).padStart(3, '0')}.dat`), Buffer.from([0, 1, 2]));
    fs.mkdirSync(path.join(many, 'zz-folder'));
    const r = await t.list(many);
    assert.equal(r.json.entries.length, 400);
    assert.equal(r.json.truncated, true);
    assert.equal(r.json.entries[0].name, 'zz-folder', 'folders first');
    assert.deepEqual(r.json.entries.slice(1, 4).map((e) => e.kind), ['code', 'code', 'code']);
  } finally { await t.close(); }
});

test('dir-list: the home and temp limits and links are as before: a link out is left out, a link to a file is that file (a secret one by either name)', async () => {
  const t = await start();
  try {
    const dir = path.join(t.dirs.home, 'links');
    fs.mkdirSync(dir);
    fs.writeFileSync(path.join(dir, 'notes.txt'), 'plain\n');
    fs.writeFileSync(path.join(dir, '.env'), 'TOKEN=x\n');
    fs.writeFileSync(path.join(t.dirs.outside, 'elsewhere.txt'), 'elsewhere\n');
    fs.symlinkSync(path.join(t.dirs.outside, 'elsewhere.txt'), path.join(dir, 'out.txt'));
    fs.symlinkSync(path.join(dir, '.env'), path.join(dir, 'innocent.txt'));      // named like a text file, is the .env
    fs.symlinkSync(path.join(dir, 'notes.txt'), path.join(dir, 'credentials.txt'));   // named like a secret, is a text file
    const r = await t.list(dir);
    const kinds = Object.fromEntries(r.json.entries.map((e) => [e.name, e.kind]));
    assert.equal('out.txt' in kinds, false, 'a link that leads out of the allowed folders is not listed');
    assert.equal(kinds['innocent.txt'], 'secret', 'judged by what it points at');
    assert.equal(kinds['credentials.txt'], 'secret', 'and by its own name');
    assert.equal(kinds['notes.txt'], 'text');
    assert.equal((await t.list(t.dirs.outside)).status, 403);
  } finally { await t.close(); }
});

test('dir-open: a source file opens as code with its language, any other text file as text, by name and by content', async () => {
  const t = await start();
  try {
    const dir = path.join(t.dirs.home, 'opens');
    fs.mkdirSync(dir);
    const files = { 'run.py': 'print("hi")\n', 'view.tsx': 'export const A = () => <b/>;\n', 'notes.txt': 'a note\n', 'LICENSE': 'MIT\n', '.gitignore': 'node_modules\n', 'data.bin': 'this is text although its name says binary\n', 'empty.txt': '' };
    for (const [name, text] of Object.entries(files)) fs.writeFileSync(path.join(dir, name), text);
    const verdict = async (name) => { const r = await t.choose(path.join(dir, name)); assert.equal(r.status, 200, name + ' ' + r.raw); return r.json; };
    const py = await verdict('run.py');
    assert.deepEqual([py.kind, py.lang, py.label, py.name, py.dir, py.size, py.id], ['code', 'python', 'Python', 'run.py', '~/opens', 12, idOf(path.join(dir, 'run.py'))]);
    assert.deepEqual([(await verdict('view.tsx')).lang, (await verdict('view.tsx')).label], ['typescript', 'TSX']);
    for (const name of ['notes.txt', 'LICENSE', '.gitignore', 'data.bin', 'empty.txt']) assert.equal((await verdict(name)).kind, 'text', name);
    assert.equal((await verdict('notes.txt')).lang, undefined, 'text has no language');
  } finally { await t.close(); }
});

test('dir-open: a file that is not text, by content (a NUL byte, bytes that are not UTF-8), or over 2 MB, is chosen and opens as a note that says why, with no contents', async () => {
  const t = await start();
  try {
    const dir = path.join(t.dirs.home, 'notes');
    fs.mkdirSync(dir);
    fs.writeFileSync(path.join(dir, 'looks-like-text.txt'), Buffer.concat([Buffer.from('start of a file'), Buffer.from([0, 255, 254]), Buffer.from('rest')]));
    fs.writeFileSync(path.join(dir, 'latin1.txt'), Buffer.from([0x63, 0x61, 0x66, 0xe9, 0x0a]));   // "café" in Latin-1: not valid UTF-8
    fs.writeFileSync(path.join(dir, 'late-latin1.txt'), Buffer.concat([Buffer.from('a'.repeat(9000)), Buffer.from([0xe9, 0x0a])]));   // the first chunk is clean, the byte after it is not
    fs.writeFileSync(path.join(dir, 'huge.log'), 'x'.repeat(2 * 1024 * 1024 + 1));
    fs.writeFileSync(path.join(dir, 'exactly.log'), 'x'.repeat(2 * 1024 * 1024));
    fs.writeFileSync(path.join(dir, 'picture.png.txt'), Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13]));
    const verdict = async (name) => (await t.choose(path.join(dir, name))).json;
    const nul = await verdict('looks-like-text.txt');
    assert.deepEqual([nul.kind, nul.why], ['note', 'binary'], 'a NUL byte in the first chunk, whatever the name says');
    assert.deepEqual([(await verdict('latin1.txt')).kind, (await verdict('latin1.txt')).why], ['note', 'binary'], 'not valid UTF-8 in the first chunk');
    assert.equal((await verdict('late-latin1.txt')).kind, 'text', 'only the first chunk decides: a stray byte later is a replacement character, not a binary file');
    const huge = await verdict('huge.log');
    assert.deepEqual([huge.kind, huge.why, huge.limit, huge.size], ['note', 'big', 2 * 1024 * 1024, 2 * 1024 * 1024 + 1]);
    assert.equal((await verdict('exactly.log')).kind, 'text', '2 MB exactly is shown');
    assert.deepEqual([(await verdict('picture.png.txt')).kind, (await verdict('picture.png.txt')).why], ['note', 'binary']);
  } finally { await t.close(); }
});

test('dir-open: Markdown, HTML and pictures keep their own limits; one over its limit is a note, a Markdown file over 512 KB is plain text', async () => {
  const t = await start();
  try {
    const dir = path.join(t.dirs.home, 'limits');
    fs.mkdirSync(dir);
    fs.writeFileSync(path.join(dir, 'big.html'), 'x'.repeat(8 * 1024 * 1024 + 1));
    fs.writeFileSync(path.join(dir, 'big.png'), Buffer.alloc(10 * 1024 * 1024 + 1, 1));
    fs.writeFileSync(path.join(dir, 'huge.md'), 'x'.repeat(2 * 1024 * 1024 + 1));
    const html = (await t.choose(path.join(dir, 'big.html'))).json;
    assert.deepEqual([html.kind, html.why, html.limit], ['note', 'big', 8 * 1024 * 1024]);
    const png = (await t.choose(path.join(dir, 'big.png'))).json;
    assert.deepEqual([png.kind, png.why, png.limit], ['note', 'big', 10 * 1024 * 1024]);
    const md = (await t.choose(path.join(dir, 'huge.md'))).json;
    assert.deepEqual([md.kind, md.why], ['note', 'big'], 'over the text limit, a Markdown file is a note too');
  } finally { await t.close(); }
});

test('text-open: the whole file, exactly as it is on disk (multi-byte characters, CRLF, no closing newline), with its language', async () => {
  const t = await start();
  try {
    const file = path.join(t.build, 'tools.py');
    const source = '#!/usr/bin/env python3\r\n# café, 日本語, 🙂\r\ndef f(x):\r\n    return "<b>&amp;</b>" + x\r\n\r\n\r\nprint(f("end"))';   // CRLF, no closing newline
    fs.writeFileSync(file, source);
    const chosen = await t.choose(file);
    const r = await t.post('text-open', { id: chosen.json.id });
    assert.equal(r.status, 200, r.raw);
    assert.equal(r.json.text, source, 'what Copy copies is this');
    assert.deepEqual([r.json.kind, r.json.lang, r.json.label, r.json.name, r.json.size], ['code', 'python', 'Python', 'tools.py', Buffer.byteLength(source)]);
    assert.ok(Math.abs(r.json.mtime - fs.statSync(file).mtimeMs / 1000) < 0.001);
    assert.equal(r.headers['cache-control'], 'no-store');
    const plain = await t.post('text-open', { id: (await t.choose(path.join(t.build, 'notes.txt'))).json.id });
    assert.deepEqual([plain.json.kind, plain.json.text, plain.json.lang], ['text', 'not a file the reader opens', undefined]);
    const large = path.join(t.build, 'large.log');
    fs.writeFileSync(large, 'line\n'.repeat(400000));   // 2,000,000 bytes: under the limit, a very long file
    const whole = await t.post('text-open', { id: (await t.choose(large)).json.id });
    assert.equal(whole.json.text.length, 2000000);
  } finally { await t.close(); }
});

test('text-open: judged again at every open: a file that became binary, grew past the limit or went is not shown as it was', async () => {
  const t = await start();
  try {
    const file = path.join(t.build, 'changes.txt');
    fs.writeFileSync(file, 'first\n');
    const id = (await t.choose(file)).json.id;
    assert.equal((await t.post('text-open', { id })).json.text, 'first\n');
    fs.writeFileSync(file, 'second\n');
    assert.equal((await t.post('text-open', { id })).json.text, 'second\n', 'as it is on disk now');
    fs.writeFileSync(file, Buffer.from([0, 1, 2, 3]));
    const binary = await t.post('text-open', { id });
    assert.deepEqual([binary.json.kind, binary.json.why, binary.json.text], ['note', 'binary', undefined]);
    fs.writeFileSync(file, 'y'.repeat(2 * 1024 * 1024 + 1));
    const big = await t.post('text-open', { id });
    assert.deepEqual([big.json.kind, big.json.why, big.json.limit, big.json.text], ['note', 'big', 2 * 1024 * 1024, undefined]);
    fs.rmSync(file);
    const gone = await t.post('text-open', { id });
    assert.equal(gone.status, 404);
    assert.equal(gone.json.code, 'gone');
  } finally { await t.close(); }
});

test('text-open: only an id dir-open registered, only for a text file, and a request names nothing but an id', async () => {
  const t = await start();
  try {
    const file = path.join(t.build, 'notes.txt');
    const guess = await t.post('text-open', { id: idOf(file) });
    assert.equal(guess.status, 404, 'the same ten letters, before anyone chose the file');
    assert.equal(guess.json.code, 'not_listed');
    const id = (await t.choose(file)).json.id;
    assert.equal((await t.post('text-open', { id })).status, 200);
    const md = await t.choose(path.join(t.build, 'MAP.md'));
    assert.equal((await t.post('text-open', { id: md.json.id })).json.code, 'not_text', 'a Markdown file is md-open\'s');
    assert.equal((await t.post('text-open', { id: (await t.choose(path.join(t.build, 'sketch.html'))).json.id })).json.code, 'not_text');
    assert.equal((await t.post('text-open', { id: (await t.choose(path.join(t.build, 'screen.png'))).json.id })).json.code, 'not_text');
    assert.equal((await t.post('md-open', { id })).json.code, 'not_markdown', 'and a text file is not md-open\'s');
    assert.equal((await t.post('html-open', { id })).json.code, 'not_html');
    assert.equal((await t.post('text-open', { id, path: file })).status, 400, 'nothing but an id');
    assert.equal((await t.post('text-open', { id: 'nope' })).status, 400);
    assert.equal((await t.post('text-open', {})).status, 400);
    fs.rmSync(file);
    fs.symlinkSync(path.join(t.dirs.outside, 'elsewhere.md'), file);
    const out = await t.post('text-open', { id });
    assert.equal(out.status, 403, 'a file replaced by a link out of the allowed folders after it was chosen is not read');
    assert.equal(out.json.code, 'outside');
  } finally { await t.close(); }
});

test('text-open: behind the same guard as every route: token, same origin, a JSON body, POST only', async () => {
  const t = await start();
  try {
    const route = '/api/transcript-reader/text-open';
    const body = { id: (await t.choose(path.join(t.build, 'notes.txt'))).json.id };
    assert.equal((await t.post('text-open', body)).status, 200);
    assert.equal((await t.request({ method: 'POST', path: route, headers: { Origin: t.origin, 'Content-Type': 'application/json' }, body })).status, 403, 'no token');
    assert.equal((await t.request({ method: 'POST', path: route, headers: { Origin: t.origin, 'Content-Type': 'application/json', [TOKEN_HEADER]: 'f'.repeat(64) }, body })).status, 403, 'wrong token');
    assert.equal((await t.post('text-open', body, { 'Sec-Fetch-Site': 'cross-site' })).status, 403, 'cross-site');
    assert.equal((await t.post('text-open', body, { Origin: 'http://evil.example' })).status, 403, 'foreign origin');
    assert.equal((await t.post('text-open', body, { Host: 'evil.example:80' })).status, 403, 'foreign host');
    assert.equal((await t.request({ method: 'POST', path: route, headers: { Origin: t.origin, [TOKEN_HEADER]: t.token, 'Content-Type': 'text/plain' }, body })).status, 415, 'not json');
    assert.equal((await t.request({ path: route, headers: { [TOKEN_HEADER]: t.token } })).status, 404, 'a GET');
    assert.deepEqual(Object.keys((await t.post('text-open', body)).headers).filter((name) => name.startsWith('access-control')), [], 'no CORS header');
  } finally { await t.close(); }
});

// ------------------------------------------------------------------------------------------------------------------------------------ files that may hold secrets

const SECRET_TEXT = 'API_TOKEN=s3cr3t-value-that-must-never-be-sent\n';

test('secrets: a .env, a key, a certificate, credentials and anything under ~/.ssh, ~/.aws or ~/.gnupg are listed, chosen as a note, and never read: no route returns their contents', async () => {
  const t = await start();
  try {
    const dir = path.join(t.dirs.home, 'project');
    fs.mkdirSync(dir);
    const secrets = ['.env', '.env.production', 'server.pem', 'tls.key', 'bundle.p12', 'id_rsa', 'id_ed25519', 'credentials.json', '.netrc'].map((name) => path.join(dir, name));
    for (const folder of ['.ssh', '.aws', '.gnupg']) { fs.mkdirSync(path.join(t.dirs.home, folder), { recursive: true }); secrets.push(path.join(t.dirs.home, folder, 'config')); }
    for (const file of secrets) fs.writeFileSync(file, SECRET_TEXT);
    for (const file of secrets) {
      const label = path.relative(t.dirs.home, file);
      const listed = await t.list(path.dirname(file));
      assert.equal(listed.json.entries.find((e) => e.name === path.basename(file)).kind, 'secret', label + ' is listed, as one that may hold secrets');
      const chosen = await t.choose(file);
      assert.equal(chosen.status, 200, label);
      assert.deepEqual([chosen.json.kind, chosen.json.why], ['note', 'secret'], label);
      assert.equal(chosen.raw.includes('s3cr3t'), false, label + ': dir-open does not send what the file holds');
      const text = await t.post('text-open', { id: chosen.json.id });
      assert.equal(text.status, 200, label);
      assert.deepEqual([text.json.kind, text.json.why, text.json.text], ['note', 'secret', undefined], label);
      assert.equal(text.raw.includes('s3cr3t'), false, label + ': text-open does not send it either');
    }
    // The examples a project commits are plain text, and a public key is not secret.
    fs.writeFileSync(path.join(dir, '.env.example'), 'API_TOKEN=\n');
    fs.writeFileSync(path.join(dir, '.env.sample'), 'API_TOKEN=\n');
    fs.writeFileSync(path.join(dir, 'id_rsa.pub'), 'ssh-rsa AAAA example\n');
    for (const name of ['.env.example', '.env.sample', 'id_rsa.pub']) {
      const chosen = (await t.choose(path.join(dir, name))).json;
      assert.equal(chosen.kind, 'text', name);
      assert.equal((await t.post('text-open', { id: chosen.id })).status, 200, name);
    }
  } finally { await t.close(); }
});

test('secrets: the other routes refuse them too: md-open and html-open on a file chosen in a folder (403 secret), and a file beside a page', async () => {
  const t = await start();
  try {
    const dir = path.join(t.dirs.home, 'docs');
    fs.mkdirSync(path.join(t.dirs.home, '.ssh'), { recursive: true });
    fs.mkdirSync(dir);
    const files = { md: path.join(dir, 'credentials.md'), html: path.join(dir, 'credentials.html'), image: path.join(dir, 'server.key.png'), dotssh: path.join(t.dirs.home, '.ssh', 'notes.md'), dotsshHtml: path.join(t.dirs.home, '.ssh', 'page.html') };
    fs.writeFileSync(files.md, '# ' + SECRET_TEXT);
    fs.writeFileSync(files.html, '<!doctype html><title>x</title>' + SECRET_TEXT);
    fs.writeFileSync(files.image, PNG);
    fs.writeFileSync(files.dotssh, '# ' + SECRET_TEXT);
    fs.writeFileSync(files.dotsshHtml, '<!doctype html>' + SECRET_TEXT);
    for (const [name, route] of [['md', 'md-open'], ['dotssh', 'md-open'], ['html', 'html-open'], ['dotsshHtml', 'html-open']]) {
      const chosen = await t.choose(files[name]);
      assert.equal(chosen.status, 200, name);
      assert.deepEqual([chosen.json.kind, chosen.json.why], ['note', 'secret'], name + ' is a note, whatever its kind of name');
      const opened = await t.post(route, { id: chosen.json.id });
      assert.equal(opened.status, 403, name + ' ' + opened.raw);
      assert.equal(opened.json.code, 'secret');
      assert.equal(opened.raw.includes('s3cr3t'), false, name);
    }
    // A key beside a page that names it is not served with the page.
    fs.writeFileSync(path.join(dir, 'page.html'), '<!doctype html><title>page</title><link rel="stylesheet" href="credentials.css"><img src="shot.png">');
    fs.writeFileSync(path.join(dir, 'credentials.css'), 'body { content: "' + SECRET_TEXT.trim() + '"; }');
    fs.writeFileSync(path.join(dir, 'shot.png'), PNG);
    const shown = await t.post('html-open', { id: (await t.choose(path.join(dir, 'page.html'))).json.id });
    assert.equal(shown.status, 200, shown.raw);
    const frame = (p) => t.request({ path: p, headers: { 'Sec-Fetch-Site': 'cross-site', 'Sec-Fetch-Mode': 'no-cors', 'Sec-Fetch-Dest': 'iframe' } });
    const base = shown.json.url.slice(0, shown.json.url.lastIndexOf('/') + 1);
    assert.equal((await frame(base + 'shot.png')).status, 200, 'a picture beside the page is served as before');
    const css = await frame(base + 'credentials.css');
    assert.equal(css.status, 404, 'a file that may hold secrets beside it is not');
    assert.equal(css.raw.includes('s3cr3t'), false);
  } finally { await t.close(); }
});

test('secrets: the refusal is the server\'s, not the page\'s: a request that never went through the page\'s note still gets no contents, and a file renamed to a secret name after it was chosen is refused', async () => {
  const t = await start();
  try {
    const dir = path.join(t.dirs.home, 'late');
    fs.mkdirSync(dir);
    const file = path.join(dir, 'plain.txt');
    fs.writeFileSync(file, SECRET_TEXT);
    const id = (await t.choose(file)).json.id;
    assert.equal((await t.post('text-open', { id })).json.kind, 'text', 'an ordinary name');
    // The same id, the same path: a link at it to a key (replaced after the choice) is judged again, by the file it now is.
    fs.rmSync(file);
    fs.writeFileSync(path.join(dir, 'server.pem'), SECRET_TEXT);
    fs.symlinkSync(path.join(dir, 'server.pem'), file);
    const after = await t.post('text-open', { id });
    assert.deepEqual([after.status, after.json.kind, after.json.why, after.json.text], [200, 'note', 'secret', undefined]);
    assert.equal(after.raw.includes('s3cr3t'), false);
  } finally { await t.close(); }
});
