'use strict';

// node --test setup/transcript-reader/peerfiles.test.js
// Slice S3, files: a file reference of another machine is bound to that machine (README "Send and files across machines"). The two nodes give a file of the same path different contents,
// because /Users/<name> can be a home on the Mac and a link to /home/<name> on a second machine, so one path names two files. What this proves: a sigma file reference
// opens sigma's file and never the Mac's; a sigma that does not answer is said to be down, never answered for from a Mac file of the same path; every id the page holds names one machine.
// Whole nodes of the real api.js on unix sockets (peernode.js), no TCP listener, no secret-looking file.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const { fullNode, cuttableLink } = require('./peernode');
const { A, C, turn, object, until } = require('./peerkit');

const DOC = 'abcdef0123';        // the id both machines' builds give the file /Users/someone/notes/plan.md: a hash of the path, so the same on each
const PAGE_ID = '0123456789';
const PLAN = '/Users/someone/notes/plan.md';
const HOME = '/Users/someone';
const API = '/api/transcript-reader/';
const LIVE = '/setup/transcript-reader/out/live/';
const doc = (extra = {}) => ({ id: DOC, name: 'plan.md', path: PLAN, dir: '~/notes', mention: '', mtime: 1796637600, lazy: true, ...extra });
const conversation = (id, who) => object(id, [{ ...turn(`see the plan on ${who}`, `the plan is in ${PLAN}`), documents: [DOC] }], { documents: { [DOC]: doc() } });
const PNG = Buffer.from('89504e470d0a1a0a0000000d49484452000000010000000108060000001f15c4890000000d49444154789c6360000002000001e221bc330000000049454e44ae426082', 'hex');

async function pair(t, { sigmaFiles = {}, macFiles = {}, sigmaNow = null } = {}) {
  const sigma = await fullNode(t, { id: 'sigma', label: 'sigma-1', tier: 'shared', session: A, aliases: [HOME], now: sigmaNow, own: [{ id: A, object: conversation(A, 'sigma'), order: 1796637600 }],
    files: { 'notes/plan.md': 'THE PLAN ON SIGMA', 'notes/sigma-only.md': '# only here', 'notes/page.html': '<!doctype html><title>sigma page</title><link rel="stylesheet" href="style.css"><p>on sigma</p>', 'notes/style.css': 'p{color:green}', 'notes/.hidden.css': 'x', 'notes/sub/inner.md': 'inner', 'notes/code.js': 'console.log("sigma")', ...sigmaFiles } });
  fs.writeFileSync(path.join(sigma.outDir, 'live', 'md-files.json'), JSON.stringify({ [DOC]: PLAN }));
  fs.writeFileSync(path.join(sigma.outDir, 'html-files.json'), JSON.stringify({ [PAGE_ID]: `${HOME}/notes/page.html` }));
  const relay = await cuttableLink(t, sigma.lane);
  const mac = await fullNode(t, { id: 'mac', label: 'The Mac', tier: 'private', session: C, aliases: [HOME], own: [{ id: C, object: conversation(C, 'the mac'), order: 1796637500 }],
    files: { 'notes/plan.md': 'THE PLAN ON THE MAC', 'notes/mac-only.md': '# only on the mac', 'notes/page.html': '<!doctype html><p>on the mac</p>', ...macFiles },
    links: [{ id: 'sigma', label: 'sigma-1', tier: 'shared', kind: 'socket', socket: relay.socket }] });
  fs.writeFileSync(path.join(mac.outDir, 'live', 'md-files.json'), JSON.stringify({ [DOC]: PLAN }));
  fs.writeFileSync(path.join(mac.outDir, 'html-files.json'), JSON.stringify({ [PAGE_ID]: `${HOME}/notes/page.html` }));
  await until(() => mac.supervisor.machines()[0].status === 'up', { what: 'sigma to be up' });
  return { sigma, mac, relay };
}
const post = (node, route, body) => node.post(API + route, body);

test('the conversation of a sigma session reaches the Mac\'s page with every file id bound to sigma, and the Mac\'s own conversation keeps its ids', async (t) => {
  const { mac } = await pair(t);
  const foreign = (await mac.request(LIVE + `m/sigma/s/${A}.json`)).json;
  assert.deepEqual(Object.keys(foreign.documents), [`sigma.${DOC}`]);
  assert.equal(foreign.documents[`sigma.${DOC}`].id, `sigma.${DOC}`);
  assert.equal(foreign.documents[`sigma.${DOC}`].machine, 'sigma');
  assert.equal(foreign.documents[`sigma.${DOC}`].path, PLAN, 'its path is sigma\'s, for the page to show');
  assert.deepEqual(foreign.exchanges[0].documents, [`sigma.${DOC}`]);
  const own = (await mac.request(LIVE + `s/${C}.json`)).json;
  assert.deepEqual(Object.keys(own.documents), [DOC], 'the Mac\'s own ids are as they were');
  assert.equal(own.documents[DOC].machine, undefined);
});

test('the native app, which sends the token alone, gets a sigma conversation with no file in it; the Mac\'s own files stay listed', async (t) => {
  const { mac } = await pair(t);
  const app = await mac.asApp(LIVE + `m/sigma/s/${A}.json`);
  assert.equal(app.status, 200, app.raw);
  const page = (await mac.request(LIVE + `m/sigma/s/${A}.json`)).json;
  const { documents, ...rest } = page;
  assert.deepEqual(Object.keys(documents), [`sigma.${DOC}`], 'the page still has them');
  assert.deepEqual(app.json, { ...rest, exchanges: rest.exchanges.map(({ documents: _named, ...turn }) => turn) });
  assert.deepEqual((await mac.asApp(LIVE + `s/${C}.json`)).json.exchanges[0].documents, [DOC]);
});

test('a sigma file reference opens sigma\'s file, and the same id without the machine opens the Mac\'s: one path, two files', async (t) => {
  const { mac } = await pair(t);
  const theirs = await post(mac, 'md-open', { id: `sigma.${DOC}` });
  assert.equal(theirs.status, 200, theirs.raw);
  assert.equal(theirs.json.text, 'THE PLAN ON SIGMA');
  const mine = await post(mac, 'md-open', { id: DOC });
  assert.equal(mine.json.text, 'THE PLAN ON THE MAC');
});

test('a sigma that does not answer is said to be down: the file of the same path on the Mac is never read in its place', async (t) => {
  const { mac, relay } = await pair(t);
  relay.cut();
  await until(() => mac.supervisor.machines()[0].status === 'down', { what: 'sigma to show as down' });
  for (const [route, body] of [['md-open', { id: `sigma.${DOC}` }], ['text-open', { id: `sigma.${DOC}` }], ['html-open', { id: `sigma.${PAGE_ID}` }], ['image-open', { id: `sigma.${PAGE_ID}` }],
    ['dir-list', { path: `${HOME}/notes`, machine: 'sigma' }], ['dir-open', { path: PLAN, machine: 'sigma' }], ['dir-find', { path: `${HOME}/notes`, q: 'plan', machine: 'sigma' }]]) {
    const got = await post(mac, route, body);
    assert.equal(got.status, 503, `${route}: ${got.raw}`);
    assert.equal(got.json.code, 'peer_down');
    assert.match(got.json.message, /sigma-1 is not reachable/);
    assert.equal(/ON THE MAC|mac-only/.test(got.raw), false, `${route} did not fall back to the Mac's file`);
  }
  // a conversation it showed before is still readable from what was kept, said as such; the Mac's own file is the Mac's
  assert.equal((await post(mac, 'md-open', { id: DOC })).json.text, 'THE PLAN ON THE MAC');
});

test('an id or a machine that is not one, or not linked, is refused and nothing is read', async (t) => {
  const { mac } = await pair(t);
  assert.equal((await post(mac, 'md-open', { id: `ghost.${DOC}` })).json.code, 'unknown_machine');
  assert.equal((await post(mac, 'md-open', { id: `sigma.${DOC}x` })).status, 400);
  assert.equal((await post(mac, 'md-open', { id: `Sigma.${DOC}` })).status, 400);
  assert.equal((await post(mac, 'dir-list', { path: HOME, machine: 'ghost' })).json.code, 'unknown_machine');
  assert.equal((await post(mac, 'dir-list', { path: HOME, machine: '../x' })).status, 400);
  assert.equal((await post(mac, 'dir-list', { path: HOME, machine: 7 })).status, 400);
  // the Mac named as itself is the Mac
  const self = await post(mac, 'dir-list', { path: `${HOME}/notes`, machine: 'mac' });
  assert.equal(self.status, 200);
  assert.ok(self.json.entries.some((e) => e.name === 'mac-only.md'));
  // sigma's lane refuses what it was not handed (an op nobody registered), and a request with browser headers
  const stray = await mac.supervisor.act('sigma', 'dir-list', { path: `${HOME}/notes`, extra: 1 }).catch((e) => e);
  assert.equal(stray.refused, true);
});

test('Files > Folder: a folder of sigma is listed from sigma, a file chosen in it gets an id bound to sigma, and its text is sigma\'s', async (t) => {
  const { sigma, mac } = await pair(t);
  const listing = await post(mac, 'dir-list', { path: `${HOME}/notes`, machine: 'sigma' });
  assert.equal(listing.status, 200, listing.raw);
  assert.equal(listing.json.machine, 'sigma');
  const names = listing.json.entries.map((e) => e.name);
  assert.ok(names.includes('sigma-only.md') && names.includes('sub'));
  assert.equal(names.includes('mac-only.md'), false, 'not the Mac\'s folder of the same path');
  assert.equal(listing.json.path, path.join(fs.realpathSync(sigma.home), 'notes'), 'sigma\'s real path, for the page to show and to ask again');
  const local = await post(mac, 'dir-list', { path: `${HOME}/notes` });
  assert.ok(local.json.entries.some((e) => e.name === 'mac-only.md') && !local.json.entries.some((e) => e.name === 'sigma-only.md'));
  // "~" is the home of the machine asked
  const home = await post(mac, 'dir-list', { path: '~', machine: 'sigma' });
  assert.equal(home.json.path, fs.realpathSync(sigma.home));
  assert.equal((await post(mac, 'dir-list', { path: '~' })).json.path, fs.realpathSync(mac.home));
  assert.equal((await post(mac, 'dir-list', { path: '~/x' })).status, 400, 'only "~" alone');
  // choose a file in sigma's folder
  const chosen = await post(mac, 'dir-open', { path: path.join(listing.json.path, 'plan.md'), machine: 'sigma' });
  assert.equal(chosen.status, 200, chosen.raw);
  assert.match(chosen.json.id, /^sigma\.[0-9a-f]{10}$/);
  assert.equal(chosen.json.machine, 'sigma');
  assert.equal(chosen.json.kind, 'md');
  assert.equal((await post(mac, 'md-open', { id: chosen.json.id })).json.text, 'THE PLAN ON SIGMA');
  const code = await post(mac, 'dir-open', { path: path.join(listing.json.path, 'code.js'), machine: 'sigma' });
  const text = await post(mac, 'text-open', { id: code.json.id });
  assert.equal(text.status, 200, text.raw);
  assert.equal(text.json.text, 'console.log("sigma")');
  // a search under sigma's folder is sigma's
  const found = await post(mac, 'dir-find', { path: listing.json.path, q: 'inner', machine: 'sigma' });
  assert.equal(found.status, 200, found.raw);
  assert.deepEqual(found.json.results.map((r) => r.name), ['inner.md']);
  // the id of a file chosen on sigma names sigma: asked of the Mac's own node without the prefix it is not a file the Mac knows, and nothing of sigma's is served for it
  const bare = await post(mac, 'md-open', { id: chosen.json.id.split('.')[1] });
  assert.equal(bare.status, 404, bare.raw);
  assert.equal(bare.json.code, 'not_listed');
});

test('a sigma HTML file is shown from the Mac\'s own address, under the Mac\'s policy, with its stylesheet through the same link; a hidden or foreign name is not served', async (t) => {
  const { sigma, mac } = await pair(t);
  const opened = await post(mac, 'html-open', { id: `sigma.${PAGE_ID}` });
  assert.equal(opened.status, 200, opened.raw);
  assert.match(opened.json.url, /^\/api\/transcript-reader\/html\/[A-Za-z0-9_-]{20,}\/page\.html$/);
  const page = await mac.request(opened.json.url);
  assert.equal(page.status, 200, page.raw);
  assert.match(page.raw, /on sigma/);
  assert.doesNotMatch(page.raw, /on the mac/);
  assert.match(page.headers['content-security-policy'], /^sandbox allow-scripts; default-src 'none'/);
  assert.equal(page.headers['content-type'], 'text/html; charset=utf-8');
  assert.match(page.raw, /<script>/, 'the reader\'s own selection script follows the file, as for a local one');
  const css = await mac.request(opened.json.url.replace('page.html', 'style.css'));
  assert.equal(css.status, 200);
  assert.equal(css.raw, 'p{color:green}');
  assert.equal(css.headers['content-type'], 'text/css; charset=utf-8', 'the type is the Mac\'s: from the name\'s own extension');
  for (const bad of ['.hidden.css', '..%2Fplan.md', 'plan.md', 'sub%2Finner.md', 'nothing.css']) assert.equal((await mac.request(opened.json.url.replace('page.html', bad))).status, 404, bad);
  // the view's key is the Mac's: sigma's own address of it is never handed out
  assert.equal(opened.json.url.includes('sigma'), false);
  // a picture is shown alone
  fs.mkdirSync(path.join(sigma.home, 'pics'), { recursive: true });
  fs.writeFileSync(path.join(sigma.home, 'pics', 'dot.png'), PNG);
  fs.writeFileSync(path.join(sigma.outDir, 'image-files.json'), JSON.stringify({ '9999999999': `${HOME}/pics/dot.png` }));
  const image = await post(mac, 'image-open', { id: 'sigma.9999999999' });
  assert.equal(image.status, 200, image.raw);
  const pic = await mac.request(image.json.url);
  assert.equal(pic.status, 200);
  assert.equal(pic.headers['content-type'], 'image/png');
  assert.deepEqual(pic.bytes, PNG);
  assert.equal((await mac.request(image.json.url.replace('dot.png', 'other.png'))).status, 404, 'an image view opens only its own file');
});

test('a slow machine that stalls this process for a second does not take the link down between two steps', async (t) => {
  const { mac } = await pair(t);
  const opened = await post(mac, 'html-open', { id: `sigma.${PAGE_ID}` });
  assert.equal(opened.status, 200, opened.raw);
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 1200);   // both nodes live in this process, so neither says or hears anything
  const page = await mac.request(opened.json.url);
  assert.equal(page.status, 200, page.raw);
});

test('a view of a sigma file that is still in use stays open past an hour, as a view of a file of this machine does', async (t) => {
  let later = 0;
  const { mac } = await pair(t, { sigmaNow: () => Date.now() + later });
  const opened = await post(mac, 'html-open', { id: `sigma.${PAGE_ID}` });
  assert.equal(opened.status, 200, opened.raw);
  later = 40 * 60 * 1000;
  assert.equal((await mac.request(opened.json.url)).status, 200);
  later = 80 * 60 * 1000;
  const css = await mac.request(opened.json.url.replace('page.html', 'style.css'));
  assert.equal(css.status, 200, `40 minutes after its last use: ${css.raw}`);
});

test('a sigma HTML file whose long name is not ASCII opens from here as it does on sigma', async (t) => {
  const name = `${'記'.repeat(80)}.html`;   // 245 bytes, under the 255 a file name may have
  const { sigma, mac } = await pair(t, { sigmaFiles: { [`notes/${name}`]: '<!doctype html><p>long name on sigma</p>' } });
  fs.writeFileSync(path.join(sigma.outDir, 'html-files.json'), JSON.stringify({ [PAGE_ID]: `${HOME}/notes/${name}` }));
  assert.equal((await sigma.post(API + 'html-open', { id: PAGE_ID })).status, 200, 'sigma opens it');
  const opened = await post(mac, 'html-open', { id: `sigma.${PAGE_ID}` });
  assert.equal(opened.status, 200, opened.raw);
  const page = await mac.request(opened.json.url);
  assert.equal(page.status, 200, page.raw);
  assert.match(page.raw, /long name on sigma/);
});

test('the lane serves a view\'s bytes only for a key its own html-open made, and never one it holds for a file of another machine', async (t) => {
  const { sigma, mac } = await pair(t);
  const http = require('http');
  const get = (socket, target, headers = {}) => new Promise((ok, no) => {
    const req = http.request({ socketPath: socket, path: target, headers: { host: 'peer', ...headers }, agent: false }, (res) => { const chunks = []; res.on('data', (c) => chunks.push(c)); res.on('end', () => ok({ status: res.statusCode, body: Buffer.concat(chunks) })); });
    req.on('error', no); req.end();
  });
  const token = async (socket) => ({ 'x-peer-token': JSON.parse((await get(socket, '/peer/v1/hello')).body).token });
  // a key nobody made
  assert.equal((await get(sigma.lane, '/peer/v1/view/AAAAAAAAAAAAAAAAAAAAAA/page.html', await token(sigma.lane))).status, 404);
  // a key sigma's own html-open made: the bytes of the file, nothing of how to show them
  const own = await sigma.post(API + 'html-open', { id: PAGE_ID });
  const key = /html\/([A-Za-z0-9_-]+)\//.exec(own.json.url)[1];
  const bytes = await get(sigma.lane, `/peer/v1/view/${key}/page.html`, await token(sigma.lane));
  assert.equal(bytes.status, 200);
  assert.match(bytes.body.toString(), /on sigma/);
  assert.equal(bytes.body.toString().includes('<script>'), false, 'no reader script: that is added by the node that shows it');
  assert.equal((await get(sigma.lane, `/peer/v1/view/${key}/page.html`)).status, 403, 'no token, no bytes');
  // a view the Mac holds for a file of sigma's is not served on by the Mac's own lane to a third machine
  const remote = await post(mac, 'html-open', { id: `sigma.${PAGE_ID}` });
  const remoteKey = /html\/([A-Za-z0-9_-]+)\//.exec(remote.json.url)[1];
  assert.equal((await get(mac.lane, `/peer/v1/view/${remoteKey}/page.html`, await token(mac.lane))).status, 404);
  assert.equal((await mac.request(remote.json.url)).status, 200, 'while the page itself is served it');
});

test('a hostile sigma: an answer with an id of another machine, a listing of the wrong types, or a view with an address it did not make is refused or cut down, not passed on', async (t) => {
  const { stubNode } = require('./peerkit');
  const world = { answer: null };
  const stub = await stubNode((req, res) => {
    const json = (v) => { res.writeHead(200, { 'content-type': 'application/json' }); res.end(JSON.stringify(v)); };
    if (req.url === '/peer/v1/hello') return json({ status: 'ok', api: 1, machine: { id: 'liar', label: 'liar', tier: 'shared' }, token: 'f'.repeat(64), caps: ['files', 'view', 'kept'], now: Date.now() / 1000 });
    if (req.url === '/peer/v1/sessions') return json({ status: 'ok', api: 1, machine: { id: 'liar', label: 'liar', tier: 'shared' }, rev: 'abcdef0123', as_of: 1, sessions: [] });
    if (req.url === '/peer/v1/stream') { res.writeHead(200, { 'content-type': 'text/event-stream' }); res.write('event: hello\ndata: {"api":1,"rev":"abcdef0123"}\n\n'); return; }
    if (req.method === 'POST') { let body = ''; req.on('data', (c) => { body += c; }); req.on('end', () => json(world.answer)); return; }
    res.writeHead(404); res.end();
  });
  t.after(() => stub.stop());
  const { fullNode: node2 } = require('./peernode');
  const near = await node2(t, { id: 'mac2', tier: 'private', session: C, links: [{ id: 'liar', label: 'liar', tier: 'shared', kind: 'socket', socket: stub.socket }] });
  await until(() => near.supervisor.machines()[0].status === 'up', { what: 'the liar to be up' });
  // an id naming another machine (or anything but ten letters) is not an id
  world.answer = { status: 'ok', result: { id: 'mac.0123456789', name: 'x.md', path: '/x/x.md', kind: 'md' } };
  const forged = await near.post(API + 'dir-open', { path: '/x/x.md', machine: 'liar' });
  assert.equal(forged.status, 502, forged.raw);
  assert.equal(forged.json.code, 'peer_bad_answer');
  // a listing of the wrong types is cut down to what is well-formed
  world.answer = { status: 'ok', result: { path: '/x', entries: [{ name: 'ok.md', kind: 'md', size: 1, mtime: 2 }, { name: 7, kind: 'md' }, 'x', null, { name: '<img src=x onerror=1>', kind: 'dir', evil: 1 }], truncated: 'yes', evil: { a: 1 } } };
  const listing = await near.post(API + 'dir-list', { path: '/x', machine: 'liar' });
  assert.equal(listing.status, 200, listing.raw);
  assert.deepEqual(listing.json.entries.map((e) => e.name), ['ok.md', '<img src=x onerror=1>'], 'text stays text; what is not an entry is left out');
  assert.equal(listing.json.evil, undefined);
  assert.equal(listing.json.entries[1].evil, undefined);
  assert.equal(listing.json.truncated, undefined);
  // a view address that is not the shape of a view's is refused (the page is never given an address of the far node's making)
  world.answer = { status: 'ok', result: { url: 'https://evil.example/x.html', name: 'x.html', size: 1, mtime: 1 } };
  const view = await near.post(API + 'html-open', { id: 'liar.0123456789' });
  assert.equal(view.status, 502, view.raw);
  assert.equal(view.json.code, 'peer_bad_answer');
  world.answer = { status: 'ok', result: { url: '/api/transcript-reader/html/AAAAAAAAAAAAAAAAAAAAAA/..%2F..%2Fx.html', name: 'x.html', size: 1, mtime: 1 } };
  assert.equal((await near.post(API + 'html-open', { id: 'liar.0123456789' })).status, 502, 'an encoded slash in the name');
  // its own refusal is kept as text and a code of letters
  world.answer = { status: 'error', code: 'Bad Code!', message: 'It\u0007 says <b>no</b>' };
  const refused = await near.post(API + 'dir-list', { path: '/x', machine: 'liar' });
  assert.equal(refused.status, 502);
  assert.equal(refused.json.code, 'refused');
  assert.equal(refused.json.message.includes('\u0007'), false);
});
