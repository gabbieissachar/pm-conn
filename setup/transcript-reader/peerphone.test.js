'use strict';

// node --test setup/transcript-reader/peerphone.test.js
// The Mac's phone and another machine's sessions (README "Send and files across machines"): a phone does with a sigma session what it does with one of the Mac's (send, photos, stars, pins,
// pinned folders, files), under the same passcode-again and read-only rules, and of sigma's files it gets what sigma's own phone scope allows: what sigma's computer side reads, or, when sigma
// names folders for its phones (CONN_READER_PHONE_ROOTS), only those. Whole nodes of the real api.js on unix
// sockets (peernode.js); the Mac's phone listener runs the real tailnet guard with only the sign-in step stood in. No TCP listener, no passcode file, no secret-looking file.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const { fullNode, cuttableLink } = require('./peernode');
const { A, C, turn, object, until } = require('./peerkit');

const API = '/api/transcript-reader/';
const LIVE = '/setup/transcript-reader/out/live/';
const HOME = '/Users/someone';
const KEY = 'u123456789ab:reply';
const INSIDE = 'abcdef0123';     // a markdown file under ~/workspace, one of the phone's folders
const OUTSIDE = 'fedcba9876';    // one under ~/notes, which the laptop may open and the phone may not
const PAGE_IN = '0123456789';
const PAGE_OUT = '9876543210';
const PNG = Buffer.from('89504e470d0a1a0a0000000d49484452000000010000000108060000001f15c4890000000d49444154789c6360000002000001e221bc330000000049454e44ae426082', 'hex');
const STEP_UP = 15 * 60 * 1000;
const NARROWED = { CONN_READER_PHONE_ROOTS: '@default' };   // a machine that holds its phones to ~/workspace and the Firstmate data folders

// sigma-1, with its files under its home; `env` is its environment (by default it holds its phones to its folders).
async function sigmaNode(t, { env = NARROWED, permissions = false } = {}) {
  const sigma = await fullNode(t, { id: 'sigma', label: 'sigma-1', tier: 'shared', session: A, aliases: [HOME], permissions, env, own: [{ id: A, object: object(A, [turn('hello from sigma', 'reply on sigma')]), order: 1796637600 }],
    files: { 'workspace/p/plan.md': 'THE PLAN ON SIGMA', 'workspace/p/code.js': 'console.log("sigma")', 'workspace/p/dot.png': PNG, 'workspace/p/page.html': '<!doctype html><title>sigma</title><link rel="stylesheet" href="style.css"><p>on sigma</p>',
      'workspace/p/style.css': 'p{color:green}', 'workspace/p/.hidden.css': 'p{color:red}', 'workspace/p/sub/inner.md': 'inner', 'notes/private.md': 'NOT FOR THE PHONE', 'notes/page.html': '<!doctype html><p>not for the phone</p>' } });
  // A link inside the page's folder to a dot file there: the laptop's view follows it, the phone's scope refuses what it leads to.
  fs.symlinkSync('.hidden.css', path.join(sigma.home, 'workspace', 'p', 'alias.css'));
  fs.writeFileSync(path.join(sigma.outDir, 'live', 'md-files.json'), JSON.stringify({ [INSIDE]: `${HOME}/workspace/p/plan.md`, [OUTSIDE]: `${HOME}/notes/private.md` }));
  fs.writeFileSync(path.join(sigma.outDir, 'html-files.json'), JSON.stringify({ [PAGE_IN]: `${HOME}/workspace/p/page.html`, [PAGE_OUT]: `${HOME}/notes/page.html` }));
  return sigma;
}

async function pair(t, { phone = {}, env = {}, sigmaEnv = NARROWED, permissions = false } = {}) {
  const sigma = await sigmaNode(t, { permissions, env: sigmaEnv });
  const relay = await cuttableLink(t, sigma.lane);
  const mac = await fullNode(t, { id: 'mac', label: 'The Mac', tier: 'private', session: C, aliases: [HOME], phone, env, own: [{ id: C, object: object(C, [turn('hello from the mac', 'reply on the mac')]), order: 1796637500 }],
    links: [{ id: 'sigma', label: 'sigma-1', tier: 'shared', kind: 'socket', socket: relay.socket }] });
  await until(() => mac.supervisor.machines()[0].status === 'up', { what: 'sigma to be up' });
  return { sigma, mac, relay };
}
const onPhone = (mac, route, body) => mac.phone.post(API + route, body);
const sendBody = (text) => ({ session_id: A, text, machine: 'sigma', send_id: `phone-${Math.random().toString(36).slice(2, 14)}` });
const sent = (relay) => relay.delivered.map((line) => line.replace(/^POST \/peer\/v1\/do\/| HTTP.*$/g, ''));

test('the phone\'s list holds sigma\'s session and marks no machine read only', async (t) => {
  const { mac } = await pair(t);
  const list = await mac.phone.request(LIVE + 'index.json');
  assert.equal(list.status, 200, list.raw);
  assert.ok(list.json.conversations.some((c) => c.id === A && c.machine === 'sigma'));
  assert.deepEqual(list.json.machines.map((m) => [m.id, Object.hasOwn(m, 'phone')]), [['mac', false], ['sigma', false]]);
});

test('a phone sends a photo and a message to a sigma pane', async (t) => {
  const { sigma, mac } = await pair(t);
  const up = await onPhone(mac, 'upload', { name: 'dot.png', data: PNG.toString('base64'), machine: 'sigma' });
  assert.equal(up.status, 200, up.raw);
  const done = await onPhone(mac, 'send', { ...sendBody('from the phone'), images: [up.json.id] });
  assert.equal(done.status, 200, done.raw);
  assert.equal(done.json.machine, 'sigma');
  assert.equal(sigma.herdr.prompts.length, 1);
  assert.match(sigma.herdr.prompts[0], /^from the phone/);
  assert.ok(sigma.herdr.prompts[0].includes(up.json.id), 'the photo\'s path on sigma is in what was typed');
});

test('a passcode typed over 15 minutes ago is asked again before a photo or a message leaves for sigma', async (t) => {
  const { sigma, mac, relay } = await pair(t);
  mac.phone.authAge = STEP_UP + 1;
  for (const [route, body] of [['upload', { name: 'dot.png', data: PNG.toString('base64'), machine: 'sigma' }], ['send', sendBody('too late')]]) {
    const refused = await onPhone(mac, route, body);
    assert.equal(refused.status, 401, refused.raw);
    assert.equal(refused.json.code, 'step_up_required');
  }
  assert.deepEqual(relay.delivered, [], 'nothing reached sigma');
  assert.deepEqual(sigma.herdr.prompts, []);
});

test('a phone set to read only changes nothing on sigma and still reads its files', async (t) => {
  const { sigma, mac, relay } = await pair(t, { env: { CONN_READER_PHONE_READONLY: '1' } });
  const changes = [['send', sendBody('no')], ['upload', { name: 'dot.png', data: PNG.toString('base64'), machine: 'sigma' }], ['stars', { op: 'star', conv: A, machine: 'sigma' }],
    ['pins', { op: 'pin', key: KEY, conv: A, at: 1796637600, machine: 'sigma' }], ['folder-pins', { op: 'add', path: `${HOME}/workspace/p`, machine: 'sigma' }],
    ['hidden', { op: 'hide', key: KEY, conv: A, at: 1796637600, machine: 'sigma' }]];
  for (const [route, body] of changes) {
    const refused = await onPhone(mac, route, body);
    assert.equal(refused.json.code, 'phone_read_only', `${route}: ${refused.raw}`);
  }
  assert.deepEqual(relay.delivered, []);
  assert.deepEqual(sigma.herdr.prompts, []);
  assert.equal((await onPhone(mac, 'md-open', { id: `sigma.${INSIDE}` })).json.text, 'THE PLAN ON SIGMA');
});

test('a phone stars and pins on a sigma session, and sigma keeps both', async (t) => {
  const { sigma, mac } = await pair(t);
  const starred = await onPhone(mac, 'stars', { op: 'star', conv: A, machine: 'sigma' });
  assert.equal(starred.status, 200, starred.raw);
  assert.deepEqual(starred.json.stars.map((s) => [s.conv, s.machine]), [[A, 'sigma']]);
  const pinned = await onPhone(mac, 'pins', { op: 'pin', key: KEY, conv: A, at: 1796637600, machine: 'sigma' });
  assert.equal(pinned.status, 200, pinned.raw);
  assert.deepEqual((await sigma.request(API + 'stars')).json.stars.map((s) => s.conv), [A]);
  assert.deepEqual((await sigma.request(API + 'pins')).json.pins.map((p) => p.conv), [A]);
});

test('a phone opens sigma\'s files under its folders, each asked for by the phone\'s own name, and nothing of sigma\'s outside them', async (t) => {
  const { mac, relay } = await pair(t);
  const listed = await onPhone(mac, 'dir-list', { path: `${HOME}/workspace/p`, machine: 'sigma' });
  assert.equal(listed.status, 200, listed.raw);
  assert.equal(listed.json.machine, 'sigma');
  assert.equal(listed.raw.includes('.hidden.css'), false, 'no dot file is named to a phone');
  const found = await onPhone(mac, 'dir-find', { path: `${HOME}/workspace`, q: 'inner', machine: 'sigma' });
  assert.equal(found.status, 200, found.raw);
  assert.ok(found.raw.includes('inner.md'));
  const code = await onPhone(mac, 'dir-open', { path: `${HOME}/workspace/p/code.js`, machine: 'sigma' });
  assert.equal(code.status, 200, code.raw);
  assert.equal((await onPhone(mac, 'text-open', { id: code.json.id })).json.text, 'console.log("sigma")');
  assert.equal((await onPhone(mac, 'md-open', { id: `sigma.${INSIDE}` })).json.text, 'THE PLAN ON SIGMA');
  const image = await onPhone(mac, 'dir-open', { path: `${HOME}/workspace/p/dot.png`, machine: 'sigma' });
  assert.equal((await onPhone(mac, 'image-open', { id: image.json.id })).status, 200);
  assert.deepEqual(sent(relay).filter((op) => !op.startsWith('phone-')), [], 'every one by the phone\'s name');

  for (const [route, body] of [['dir-list', { path: `${HOME}/notes`, machine: 'sigma' }], ['dir-open', { path: `${HOME}/notes/private.md`, machine: 'sigma' }], ['dir-open', { path: `${HOME}/workspace/p/.hidden.css`, machine: 'sigma' }],
    ['md-open', { id: `sigma.${OUTSIDE}` }], ['html-open', { id: `sigma.${PAGE_OUT}` }]]) {
    const refused = await onPhone(mac, route, body);
    assert.equal(refused.status, 403, `${route} ${JSON.stringify(body)}: ${refused.raw}`);
    assert.equal(refused.json.code, 'outside');
    assert.equal(refused.raw.includes('NOT FOR THE PHONE'), false);
  }
  // the laptop's page keeps the wider scope, so it is the phone that is held, not the file
  assert.equal((await mac.post(API + 'md-open', { id: `sigma.${OUTSIDE}` })).json.text, 'NOT FOR THE PHONE');
});

test('a sigma that names no folders gives a phone what it gives the laptop, asked for by the phone\'s own names all the same', async (t) => {
  const { mac, relay } = await pair(t, { sigmaEnv: {} });
  assert.equal((await onPhone(mac, 'md-open', { id: `sigma.${OUTSIDE}` })).json.text, 'NOT FOR THE PHONE');
  assert.equal((await onPhone(mac, 'html-open', { id: `sigma.${PAGE_OUT}` })).status, 200);
  for (const [route, body] of [['dir-list', { path: `${HOME}/notes`, machine: 'sigma' }], ['dir-open', { path: `${HOME}/workspace/p/.hidden.css`, machine: 'sigma' }], ['dir-list', { path: '~', machine: 'sigma' }]]) {
    const [laptop, phone] = [await mac.post(API + route, body), await onPhone(mac, route, body)];
    assert.equal(phone.status, 200, `${route} ${JSON.stringify(body)}: ${phone.raw}`);
    assert.deepEqual(phone.json, laptop.json, `${route} ${JSON.stringify(body)}`);
  }
  assert.deepEqual(sent(relay).filter((op) => op.startsWith('phone-')).length, 5, 'the phone\'s five by the phone\'s name');
});

test('the setting is each machine\'s own: a Mac that holds its phones to named folders does not hold them on a sigma that names none', async (t) => {
  const { mac } = await pair(t, { env: NARROWED, sigmaEnv: {} });
  assert.equal((await onPhone(mac, 'md-open', { id: `sigma.${OUTSIDE}` })).json.text, 'NOT FOR THE PHONE', 'sigma judges its own files');
});

test('a page of a sigma file opens on the phone under the phone\'s scope, and a view the laptop opened is not the phone\'s', async (t) => {
  const { mac } = await pair(t);
  const theirs = await onPhone(mac, 'html-open', { id: `sigma.${PAGE_IN}` });
  assert.equal(theirs.status, 200, theirs.raw);
  const view = (who, url) => who.request(url, { headers: { 'sec-fetch-mode': 'navigate', 'sec-fetch-dest': 'iframe' } });
  const shown = await view(mac.phone, theirs.json.url);
  assert.equal(shown.status, 200, shown.raw);
  assert.ok(shown.raw.includes('on sigma'));
  const sibling = (url, name) => url.replace(/[^/]+$/, name);
  assert.equal((await view(mac.phone, sibling(theirs.json.url, 'style.css'))).status, 200);
  assert.equal((await view(mac.phone, sibling(theirs.json.url, 'alias.css'))).status, 404, 'a link to a dot file is not followed for a phone');

  const laptops = await mac.post(API + 'html-open', { id: `sigma.${PAGE_IN}` });
  assert.equal((await view(mac, sibling(laptops.json.url, 'alias.css'))).status, 200, 'the laptop\'s view follows it');
  assert.equal((await view(mac.phone, laptops.json.url)).status, 404, 'the laptop\'s view is not served to the phone');
});

test('the phone is told of sigma\'s pinned folders only as sigma\'s phone scope gives them, and the laptop keeps the whole list', async (t) => {
  const { mac } = await pair(t);
  const pins = (answer) => answer.json.pins.filter((p) => p.machine === 'sigma').map((p) => p.shown.replace(/^~\//, '')).sort();
  for (const folder of ['notes', 'workspace/p']) assert.equal((await mac.post(API + 'folder-pins', { op: 'add', path: `${HOME}/${folder}`, machine: 'sigma' })).status, 200);
  await until(async () => pins(await mac.phone.request(API + 'folder-pins')).length === 1, { what: 'the phone\'s view of sigma\'s pinned folders' });
  assert.deepEqual(pins(await mac.phone.request(API + 'folder-pins')), ['workspace/p']);
  const refused = await onPhone(mac, 'folder-pins', { op: 'add', path: `${HOME}/notes`, machine: 'sigma' });
  assert.equal(refused.json.code, 'outside', refused.raw);
  const added = await onPhone(mac, 'folder-pins', { op: 'add', path: `${HOME}/workspace`, machine: 'sigma' });
  assert.equal(added.status, 200, added.raw);
  assert.deepEqual(pins(added), ['workspace', 'workspace/p']);
  await until(async () => pins(await mac.request(API + 'folder-pins')).length === 3, { what: 'the laptop\'s list to follow' });
  assert.deepEqual(pins(await mac.request(API + 'folder-pins')), ['notes', 'workspace', 'workspace/p']);
});

test('the Folder view\'s "home" is, for a narrowed phone, its first folder: on sigma when the machine is chosen, and on the Mac when it is chosen back', async (t) => {
  const { mac } = await pair(t, { env: NARROWED });
  fs.mkdirSync(path.join(mac.home, 'workspace', 'mine'), { recursive: true });
  for (const [machine, has] of [['sigma', 'p'], [undefined, 'mine']]) {
    const listed = await onPhone(mac, 'dir-list', { path: '~', ...(machine ? { machine } : {}) });
    assert.equal(listed.status, 200, listed.raw);
    assert.match(listed.json.path, /\/workspace$/);
    assert.deepEqual(listed.json.entries.map((e) => e.name), [has]);
    assert.equal((await onPhone(mac, 'dir-find', { path: '~', q: has, ...(machine ? { machine } : {}) })).status, 200);
  }
  // the laptop's "home" is still the home folder
  assert.doesNotMatch((await mac.post(API + 'dir-list', { path: '~', machine: 'sigma' })).json.path, /workspace/);
});

test('the phone\'s poll stamp of pinned folders is the revision of the list the phone is shown, also when sigma\'s copy gives a phone none', async (t) => {
  const { mac, relay } = await pair(t);
  relay.olderNode = true;
  assert.equal((await mac.post(API + 'folder-pins', { op: 'add', path: `${HOME}/workspace/p`, machine: 'sigma' })).status, 200);
  const rev = async (who) => [(await who.request(API + 'state')).json.stamps.folderpins, (await who.request(API + 'folder-pins')).json.rev];
  await until(async () => (await rev(mac))[0] > 0, { what: 'the laptop\'s stamp to move' });
  const [laptopStamp, laptopList] = await rev(mac);
  assert.equal(laptopStamp, laptopList);
  const [stamp, list] = await rev(mac.phone);
  assert.equal(stamp, list);
});

test('the phone is told why no machine is down: the reason can quote ssh and its alias, so the phone gets the display name alone', async (t) => {
  const { mac, relay } = await pair(t);
  const sigma = async (who) => (await who.request(LIVE + 'index.json')).json.machines.find((m) => m.id === 'sigma');
  relay.cut();
  await until(async () => (await sigma(mac)).status !== 'up', { what: 'the laptop to see sigma down' });
  const laptop = await sigma(mac);
  assert.ok(laptop.reason && laptop.reason !== 'connecting', JSON.stringify(laptop));
  const phone = await sigma(mac.phone);
  assert.deepEqual([phone.label, phone.status, phone.reason], ['sigma-1', laptop.status, '']);
  assert.equal('ssh' in phone, false);
});

test('a phone hides a message of a sigma session and shows it again, and sigma keeps the list', async (t) => {
  const { sigma, mac } = await pair(t);
  const hidden = await onPhone(mac, 'hidden', { op: 'hide', key: KEY, conv: A, at: 1796637600, machine: 'sigma' });
  assert.equal(hidden.status, 200, hidden.raw);
  assert.deepEqual(hidden.json.hidden.map((h) => [h.key, h.conv, h.machine]), [[KEY, A, 'sigma']]);
  assert.deepEqual((await sigma.request(API + 'hidden')).json.hidden.map((h) => h.key), [KEY]);
  // the phone's list and its poll stamp count the same thing
  const list = (await mac.phone.request(API + 'hidden')).json;
  assert.deepEqual(list.hidden.map((h) => h.machine), ['sigma']);
  assert.equal((await mac.phone.request(API + 'state')).json.stamps.hidden, list.rev);
  const shown = await onPhone(mac, 'hidden', { op: 'unhide', key: KEY, machine: 'sigma' });
  assert.equal(shown.status, 200, shown.raw);
  assert.deepEqual((await sigma.request(API + 'hidden')).json.hidden, []);
});

// Another machine used to be refused on the phone by one function. It is gone: a change merged from a branch that still calls it would parse and then fail only when its route is asked.
test('nothing in the reader still calls the removed refusal of another machine on the phone', () => {
  const dir = __dirname;
  const calling = fs.readdirSync(dir).filter((name) => name.endsWith('.js') && !name.endsWith('.test.js')).filter((name) => /\brefusePhone\b/.test(fs.readFileSync(path.join(dir, name), 'utf8')));
  assert.deepEqual(calling, []);
});

test('sigma restarted with fewer phone folders stops naming the dropped one to the phone, though its pins did not change', async (t) => {
  const { sigma, mac, relay } = await pair(t);
  assert.equal((await mac.post(API + 'folder-pins', { op: 'add', path: `${HOME}/workspace/p`, machine: 'sigma' })).status, 200);
  const phonePins = async () => (await mac.phone.request(API + 'folder-pins')).json.pins.map((p) => p.path);
  await until(async () => (await phonePins()).length === 1, { what: 'the phone\'s view of sigma\'s pinned folder' });
  const narrower = await sigmaNode(t, { env: { CONN_READER_PHONE_ROOTS: '~/notes' } });
  fs.copyFileSync(path.join(sigma.base, 'folderpins.json'), path.join(narrower.base, 'folderpins.json'));
  relay.far = narrower.lane;
  relay.cut();
  await until(() => mac.supervisor.machines()[0].status !== 'up', { what: 'sigma to be down' });
  relay.mend();
  await until(() => mac.supervisor.machines()[0].status === 'up', { what: 'sigma to be back' });
  await until(async () => (await phonePins()).length === 0, { what: 'the folder outside sigma\'s new list to leave the phone\'s view' });
  assert.equal((await mac.request(API + 'folder-pins')).json.pins.length, 1, 'the laptop keeps it');
});

test('a sigma whose copy does not know the phone\'s names is refused: no file is asked for under the laptop\'s scope', async (t) => {
  const { mac, relay } = await pair(t);
  relay.olderNode = true;
  for (const [route, body] of [['dir-list', { path: `${HOME}/workspace/p`, machine: 'sigma' }], ['md-open', { id: `sigma.${INSIDE}` }], ['html-open', { id: `sigma.${PAGE_IN}` }]]) {
    const refused = await onPhone(mac, route, body);
    assert.equal(refused.status, 502, `${route}: ${refused.raw}`);
    assert.equal(refused.json.code, 'peer_old_node');
    assert.match(refused.json.message, /copy it again/);
  }
  assert.deepEqual(sent(relay).filter((op) => !op.startsWith('phone-')), []);
  // what needs no file scope still works with that copy
  assert.equal((await onPhone(mac, 'send', sendBody('still sends'))).status, 200);
});

test('a phone\'s answer for a sigma ask meets the passcode rule before it leaves, and sigma refuses one it does not hold', async (t) => {
  const { mac, relay } = await pair(t, { permissions: true });
  const body = { id: 'p0123456789ab', shown: 'x', decision: 'allow', machine: 'sigma' };
  mac.phone.authAge = STEP_UP + 1;
  const stale = await onPhone(mac, 'permission-answer', body);
  assert.equal(stale.json.code, 'step_up_required', stale.raw);
  assert.deepEqual(relay.delivered, [], 'nothing reached sigma');
  mac.phone.authAge = 0;
  const gone = await onPhone(mac, 'permission-answer', body);
  assert.equal(gone.status, 409, gone.raw);
  assert.equal(gone.json.code, 'gone');
});
