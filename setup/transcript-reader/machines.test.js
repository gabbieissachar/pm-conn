'use strict';

// node --test setup/transcript-reader/machines.test.js
// The page's rules for sessions of other machines (prototype/machines.js, README "One list"), and that the page the builder makes holds them where it must: the file links, the stars, the
// pins and hiding. The module runs in a bare sandbox; the page's own functions are cut out of the page the real builder fills and run on stand-ins, as lite.test.js does. The Send button, the
// picker, the chips and the loader's messages are checked in the real page by e2e/peer-hostile-check.js (by hand, headless) and hosted.test.js.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const vm = require('vm');
const { spawnSync } = require('child_process');

const PROTO = path.join(__dirname, 'prototype');
const raw = vm.runInNewContext(fs.readFileSync(path.join(PROTO, 'machines.js'), 'utf8') + '\nmachines', { Intl, Date, Array, Boolean, String, JSON });
const plain = (value) => JSON.parse(JSON.stringify(value));   // the module's values come from another realm: compare them as data
const machines = { ...raw, lines: (list) => plain(raw.lines(list)) };

const AT = Date.UTC(2026, 11, 8, 14, 2) / 1000;
const hhmm = (epoch) => new Intl.DateTimeFormat('en-GB', { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' }).format(new Date(epoch * 1000));
const block = (sigma = {}) => [{ id: 'mac', label: 'The Mac', tier: 'private', self: true, status: 'up' }, { id: 'sigma', label: 'sigma-1', tier: 'shared', status: 'up', sessions: 3, caps: ['send', 'upload', 'files', 'view', 'kept', 'permissions', 'asks', 'hidden'], ...sigma }];
const mine = { id: 'a', pane: null };
const theirs = { id: 'b', machine: 'sigma', pane: { label: 'alpha', live: true, status: 'working' } };

test('a node with no links says nothing about machines: every session is this machine\'s, nothing is greyed, no line is drawn', () => {
  for (const list of [undefined, null, [], 'x', {}]) {
    assert.equal(machines.foreign(mine), false);
    assert.equal(machines.up(list, mine), true);
    assert.equal(machines.prefix(list, mine), '');
    assert.equal(machines.unknownWords(list, mine), '');
    assert.equal(machines.sendReason(list, mine), '');
    assert.equal(machines.cachedNote(list, mine), '');
    assert.deepEqual(machines.lines(list), []);
  }
});

test('a session of another machine is named by its machine; Send is on while the machine answers and can take it, and says why when not', () => {
  assert.equal(machines.foreign(theirs), true);
  assert.equal(machines.prefix(block(), theirs), 'sigma-1 · ');
  assert.equal(machines.prefix(undefined, theirs), 'sigma · ', 'with no block the id stands in');
  assert.equal(machines.sendReason(block(), theirs), '', 'a machine that answers and can take a Send: Send is on');
  const down = machines.sendReason(block({ status: 'down', since: AT }), theirs);
  assert.equal(down, `sigma-1 is not reachable since ${hhmm(AT)}: Send is off, nothing is queued.`);
  assert.ok(down.length < 90, 'it fits the message bar\'s one line');
  assert.match(machines.sendReason(block({ status: 'needs_update' }), theirs), /^sigma-1 needs an update before it can take a Send from here/);
  assert.match(machines.sendReason(block({ caps: [] }), theirs), /sigma-1's copy of the node is older than this one and cannot take a Send yet: copy it again/);
  assert.match(machines.sendReason([{ id: 'mac', self: true }], theirs), /runs on sigma, which this page does not list/);
  assert.equal(machines.paneWords(block(), theirs), 'Herdr pane closed, was in');
  assert.equal(machines.paneWords(block({ status: 'down' }), theirs), 'Last seen in Herdr');
  assert.equal(machines.paneWords(block({ status: 'down' }), mine), 'Herdr pane closed, was in');
  for (const bad of [{ machine: '' }, { machine: 7 }, { machine: null }, null, undefined]) assert.equal(machines.foreign(bad), false, JSON.stringify(bad));
});

test('a machine that does not answer greys its sessions: "unknown since" in place of the agent\'s state, the last list shown, the time said', () => {
  const down = block({ status: 'down', since: AT, listed_at: AT - 60, reason: 'the node on sigma-1 is not answering' });
  assert.equal(machines.up(down, theirs), false);
  assert.equal(machines.unknownWords(down, theirs), 'unknown since ' + hhmm(AT));
  assert.equal(machines.unknownWords(block(), theirs), '');
  const lines = machines.lines(down);
  assert.equal(lines.length, 1, 'one line for the other machine, none for this one');
  assert.equal(lines[0].text, `sigma-1 · not reachable since ${hhmm(AT)} · showing its list, last changed at ${hhmm(AT - 60)}`);
  assert.equal(lines[0].tone, 'warn');
  assert.equal(lines[0].title, 'the node on sigma-1 is not answering');
  assert.equal(machines.lines(block({ status: 'down', since: null, sessions: 0, reason: 'connecting' }))[0].text, 'sigma-1 · connecting…');
  assert.equal(machines.lines(block({ status: 'down', since: null, sessions: 0, reason: 'ssh to sigma failed' }))[0].text, 'sigma-1 · not reachable');
  // a node started while the machine was down never saw it stop: no time for that, and the only time it holds is when the kept list last changed
  const restarted = block({ status: 'down', since: null, listed_at: AT - 3600, reason: 'the node on sigma-1 is not answering' });
  assert.equal(machines.lines(restarted)[0].text, `sigma-1 · not reachable · showing its list, last changed at ${hhmm(AT - 3600)}`);
  assert.equal(machines.unknownWords(restarted, theirs), 'unknown');
  assert.equal(machines.lines(block({ status: 'down', since: null, listed_at: 0, reason: 'x' }))[0].text, 'sigma-1 · not reachable · showing its last list');
  assert.equal(machines.cachedNote(down, { ...theirs, cachedAt: AT - 120 }), `Showing this conversation as of ${hhmm(AT - 120)}: sigma-1 is not reachable.`);
  assert.equal(machines.cachedNote(block(), { ...theirs, cachedAt: AT - 120 }), '', 'no note while the machine answers');
});

test('an up machine has a quiet line, with what was left out because this machine lists it already; one that needs an update says both commits', () => {
  assert.deepEqual(machines.lines(block({ shadowed: 2 }))[0], { id: 'sigma', text: 'sigma-1 · up · 3 sessions · 2 also on this machine, shown from here', tone: 'ok', title: '' });
  assert.equal(machines.lines(block({ sessions: 1 }))[0].text, 'sigma-1 · up · 1 session');
  assert.match(machines.lines(block({ skew: -4.5 }))[0].title, /clock is 4.5 s behind/);
  const update = machines.lines(block({ status: 'needs_update', sessions: 0, mine: { api: 1, commit: 'a'.repeat(40) }, theirs: { api: 2, commit: 'd'.repeat(40) } }))[0];
  assert.equal(update.text, 'sigma-1 · needs update (this node is at aaaaaaa, sigma-1 at ddddddd): its sessions are not listed');
  assert.equal(update.tone, 'bad');
  assert.match(machines.lines(block({ status: 'needs_update', sessions: 0, mine: { api: 1, commit: null }, theirs: { api: 2, commit: null } }))[0].text, /this node speaks version 1, sigma-1 2/);
});

// ------------------------------------------------------------------------------------------------------------------------------------------ the page uses them where it must

// The page as the real builder makes it for a mode (the same call lite.test.js makes).
const built = (mode) => {
  const done = spawnSync('python3', ['-I', '-c', 'import sys; sys.path.insert(0, sys.argv[1]); import build_prototype as b; sys.stdout.write(b.fill_template(b.TEMPLATE, "null", sys.argv[2])[0])', PROTO, mode], { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 });
  assert.equal(done.status, 0, done.stderr);
  return done.stdout;
};
const page = built('live');
// One of the page's own functions, cut out of the built page by its name (the page indents them two spaces and closes them on a line of their own).
const fn = (name) => {
  const start = page.search(new RegExp(`^  (async )?function ${name}\\(`, 'm'));
  assert.ok(start >= 0, `the page has ${name}`);
  return page.slice(start, page.indexOf('\n  }\n', start) + 5);
};
// A statement of the page that is inside a longer function, from how it starts to how it ends.
const cut = (head, tail) => { const at = page.indexOf(head); assert.ok(at >= 0, `the page has ${head.trim()}`); return page.slice(at, page.indexOf(tail, at + head.length) + tail.length); };
const constLine = (name) => { const at = page.indexOf(`  const ${name} = `); assert.ok(at >= 0, `the page has ${name}`); return page.slice(at, page.indexOf('\n', at)); };

// The page's code that acts on a session, with stand-ins for its stores. `acted` lists every store write and every server ask the code made.
function world() {
  const acted = [];
  const sessions = [{ id: 'a', ids: ['a', 'a2'], pane: null }, { id: 'b', ids: ['b'], machine: 'sigma', pane: { label: 'alpha', live: true, status: 'working' } }];
  const listed = new Map();   // the files each machine listed, as documentOfPath finds them: "<machine> <path>"
  const marked = new Set(['k4', 'k5']);   // the messages hidden
  const ctx = {
    machines: raw, HOSTED: false, canLive: true, state: { session: 1 }, link: {}, data: { sessions, machines: block(), stars: [] }, acted, listed,
    document: { scrollingElement: { scrollTop: 0 } },
    renderLive: () => acted.push('renderLive'),
    $: (tag, cls) => ({ tag, cls, dataset: {}, append() {} }),
    documentOfPath: (file, machine) => listed.get(`${machine || ''} ${file}`) || null,
    fileRefs: { vscodeUrl: (file) => 'vscode://file' + file },
    address: { build: ({ session, doc }) => `#${session}/${doc}` },
    picker: { starOf: () => null },
    stars: { all: () => [], keptOn: (key, machine) => machine || null, toggle: async (...args) => { acted.push(['star', ...args]); } },
    pins: { has: () => false, keptOn: (key, machine) => machine || null, toggle: async (...args) => { acted.push(['pin', ...args]); } },
    hiddenStore: { has: (key) => marked.has(key), keptOn: (key, machine) => machine || null, toggle: async (key, more) => { acted.push(['hide', key, more]); if (!marked.delete(key)) marked.add(key); } },
    toast: () => {},
  };
  const source = [constLine('machineOfSession'), constLine('sessionIsForeign'), constLine('sessionOf'), fn('fileRefLink'), fn('toggleStar'), fn('setHidden'), fn('togglePin')].join('\n');
  return { ctx, acted, listed, ...vm.runInNewContext(`${source}\n({ sessionIsForeign, fileRefLink, toggleStar, setHidden, togglePin })`, ctx) };
}
const writes = (w) => w.acted.filter((x) => Array.isArray(x));

test('a path in another machine\'s conversation links only to a file that machine listed, and names the machine; this machine\'s own conversation links its paths as ever', () => {
  const w = world();
  assert.equal(w.fileRefLink('/home/user/notes.md', 'notes', 'b'), null, 'a path of sigma is not a file here');
  w.listed.set('sigma /home/user/plan.md', { id: 'sigma.0123456789' });
  const there = w.fileRefLink('/home/user/plan.md', 'plan', 'b');
  assert.equal(there.cls, 'file-ref');
  assert.equal(there.tag, 'a');
  assert.equal(there.dataset.machine, 'sigma', 'no host opens a file of its own for it');
  assert.equal(there.dataset.path, undefined, 'no data-path: a host that does not know about machines cannot take it for a file of this one');
  assert.equal(there.dataset.remotePath, '/home/user/plan.md');
  assert.equal(there.href, '#b/sigma.0123456789', 'it opens in the Documents view, from that machine');
  assert.match(there.title, /\(on sigma-1\)/);
  assert.equal(w.fileRefLink('/home/user/notes.md', 'notes', 'a').href, 'vscode://file/home/user/notes.md');
  assert.equal(w.fileRefLink('/home/user/notes.md', 'notes', 'a2').href, 'vscode://file/home/user/notes.md', 'by any id the session goes by');
  assert.equal(w.fileRefLink('/home/user/notes.md', 'notes', 'a').dataset.machine, undefined);
  assert.equal(w.fileRefLink('/home/user/notes.md', 'notes', 'a').dataset.path, '/home/user/notes.md');
  assert.equal(w.fileRefLink('/home/user/notes.md', 'notes', 'a').cls, 'file-ref');
  assert.equal(w.fileRefLink('/home/user/notes.md', 'notes', undefined).href, 'vscode://file/home/user/notes.md', 'a place with no session is this machine\'s');
  assert.equal(w.fileRefLink('/home/user/notes.md', 'notes', 'nobody').href, 'vscode://file/home/user/notes.md');
  assert.equal(w.sessionIsForeign('b'), true);
  w.ctx.data.sessions[1].machine = '';
  assert.equal(w.sessionIsForeign('b'), false, 'a session with no machine is this machine\'s');
  assert.equal(w.fileRefLink('/home/user/notes.md', 'notes', 'b').href, 'vscode://file/home/user/notes.md');
});

test('a star, a pin or a hide on another machine\'s session is kept on that machine, and refused with the line that says why while it does not answer', async () => {
  const w = world();
  await w.toggleStar();
  await w.togglePin('k1', 'b', 5);
  assert.deepEqual(plain(writes(w)), [['star', 'b', { machine: 'sigma' }], ['pin', 'k1', 'b', 5, null, 'sigma']], 'both name the machine that keeps them');
  w.acted.length = 0;
  await w.setHidden('k2', 'b', 6, true, 'reply');
  await w.setHidden('k4', 'b', 6, false, 'reply');
  assert.deepEqual(plain(writes(w)), [['hide', 'k2', { conv: 'b', at: 6, machine: 'sigma' }], ['hide', 'k4', { conv: 'b', at: 6, machine: 'sigma' }]], 'hidden and shown again on sigma');
  assert.ok(!w.ctx.link.listing, 'nothing was refused');
  w.ctx.data.machines = block({ status: 'down', since: AT });
  w.acted.length = 0;
  await w.toggleStar();
  assert.equal(w.ctx.link.listing.text, `sigma-1 is not reachable since ${hhmm(AT)}, so a star cannot change now.`);
  await w.togglePin('k1', 'b', 5);
  assert.equal(w.ctx.link.listing.text, `sigma-1 is not reachable since ${hhmm(AT)}, so a pin cannot change now.`);
  await w.setHidden('k2', 'b', 6, true, 'reply');
  assert.equal(w.ctx.link.listing.text, `sigma-1 is not reachable since ${hhmm(AT)}, so what is hidden cannot change now.`);
  w.ctx.data.machines = block({ caps: ['send', 'kept'] });
  await w.setHidden('k2', 'b', 6, true, 'reply');
  assert.equal(w.ctx.link.listing.text, 'sigma-1\'s copy of the node is older than this one and cannot keep what is hidden yet: copy it again.', 'a node that keeps pins and no hides says so');
  assert.deepEqual(writes(w), [], 'nothing is queued for a machine that is down or older');
  w.ctx.link.listing = null;
  w.ctx.state.session = 0;
  await w.toggleStar();
  await w.togglePin('k3', 'a2', 7);
  await w.setHidden('k5', 'a', 8, false, 'reply');
  assert.deepEqual(plain(writes(w))[2], ['hide', 'k5', { conv: 'a', at: 8 }], 'no machine for a session of this one');
  assert.deepEqual(writes(w).map((x) => x.slice(0, 2)), [['star', 'a'], ['pin', 'k3'], ['hide', 'k5']]);
  assert.equal(w.ctx.link.listing, null, 'nothing was said about this machine\'s own');
});

test('a mark kept here on another machine\'s session is removed here, whether that machine answers or not; one kept there is changed there and waits for it', async () => {
  const load = async (machine) => {
    const asked = [], kept = machine ? { machine } : {};
    const change = async (c) => { asked.push(c); return { rev: 1, pins: [], stars: [] }; };
    const stores = vm.runInNewContext(`${fs.readFileSync(path.join(PROTO, 'pins.js'), 'utf8')}\n({ pins, stars })`, {
      HOSTED: false, canLive: true, window: { addEventListener: () => {} }, localStorage: { getItem: () => null, setItem: () => {} },
      live: {
        pinsList: async () => ({ rev: 0, pins: [{ key: 'k1', conv: 'b', at: 5, pinned: 6, ...kept }] }), pinsChange: change,
        starsList: async () => ({ rev: 0, stars: [{ conv: 'b', starred: 1, ...kept }] }), starsChange: change,
      },
    });
    await stores.pins.load();
    await stores.stars.load();
    const w = world();
    Object.assign(w.ctx, stores);
    return { w, asked };
  };
  const down = { status: 'down', since: AT };
  const press = async (machine, sigma) => {
    const { w, asked } = await load(machine);
    w.ctx.data.machines = block(sigma);
    await w.toggleStar();
    await w.togglePin('k1', 'b', 5);
    return { asked: plain(asked), said: w.ctx.link.listing ? w.ctx.link.listing.text : '' };
  };
  const here = { asked: [{ op: 'unstar', conv: 'b' }, { op: 'unpin', key: 'k1' }], said: '' };
  assert.deepEqual(await press(undefined, {}), here, 'no machine is named, so nothing is asked of sigma');
  assert.deepEqual(await press(undefined, down), here);
  assert.deepEqual(await press('sigma', {}), { asked: [{ op: 'unstar', conv: 'b', machine: 'sigma' }, { op: 'unpin', key: 'k1', machine: 'sigma' }], said: '' });
  assert.deepEqual(await press('sigma', down), { asked: [], said: `sigma-1 is not reachable since ${hhmm(AT)}, so a pin cannot change now.` });
});

// The page's own hidden store (pins.js), with a server that answers what it is given.
async function hiddenStoreOf(items) {
  const asked = [];
  const stores = vm.runInNewContext(`${fs.readFileSync(path.join(PROTO, 'pins.js'), 'utf8')}\n({ hiddenStore })`, {
    HOSTED: false, canLive: true, window: { addEventListener: () => {} }, localStorage: { getItem: () => null, setItem: () => {} },
    live: { hiddenList: async () => ({ rev: 0, hidden: items }), hiddenChange: async (c) => { asked.push(c); return { rev: 1, hidden: items }; } },
  });
  await stores.hiddenStore.load();
  return { store: stores.hiddenStore, asked };
}
const item = (machine) => ({ key: 'k1', conv: 'b', at: 5, hidden: 6, ...(machine ? { machine } : {}) });

test('what another machine says it hid hides nothing outside its own sessions, and a change goes where the mark is kept', async () => {
  const theirsOnly = await hiddenStoreOf([item('sigma')]);
  assert.equal(theirsOnly.store.has('k1', 'sigma'), true);
  assert.equal(theirsOnly.store.has('k1', null), false, 'a message of this machine\'s own session with the same id is drawn');
  assert.equal(theirsOnly.store.has('k1', 'other'), false, 'and one of a third machine');
  await theirsOnly.store.toggle('k1', { conv: 'a', at: 5 });
  assert.deepEqual(plain(theirsOnly.asked), [{ op: 'hide', key: 'k1', conv: 'a', at: 5 }], 'hiding that one adds this machine\'s own, and takes nothing off sigma');

  const mine = await hiddenStoreOf([item()]);
  assert.equal(mine.store.has('k1', 'sigma'), true, 'a mark kept here still hides a session that has moved to sigma');
  await mine.store.toggle('k1', { conv: 'b', at: 5, machine: 'sigma' });
  assert.deepEqual(plain(mine.asked), [{ op: 'unhide', key: 'k1' }], 'and is taken off here');

  const theirs = await hiddenStoreOf([item('sigma')]);
  await theirs.store.toggle('k1', { conv: 'b', at: 5, machine: 'sigma' });
  assert.deepEqual(plain(theirs.asked), [{ op: 'unhide', key: 'k1', machine: 'sigma' }]);
});

test('a hide this browser kept moves into the file even when another machine hid a message of the same id', async () => {
  const asked = [], held = new Map([['tr-hidden', JSON.stringify([{ key: 'k1', conv: 'a', at: 5, hidden: 6 }])]]);
  const stores = vm.runInNewContext(`${fs.readFileSync(path.join(PROTO, 'pins.js'), 'utf8')}\n({ hiddenStore })`, {
    HOSTED: false, canLive: true, window: { addEventListener: () => {} }, localStorage: { getItem: (k) => held.get(k) || null, setItem: (k, v) => held.set(k, v) },
    live: { hiddenList: async () => ({ rev: 0, hidden: [item('sigma')] }), hiddenChange: async (c) => { asked.push(c); return { rev: 1, hidden: [{ key: 'k1', conv: 'a', at: 5, hidden: 6 }, item('sigma')] }; } },
  });
  await stores.hiddenStore.load();
  assert.deepEqual(plain(asked), [{ op: 'hide', key: 'k1', conv: 'a', at: 5 }]);
  assert.equal(stores.hiddenStore.has('k1', null), true, 'this machine\'s own message stays hidden');
});

test('a message hidden both here and on its machine is shown again by one press, and counts once', async () => {
  let marks = [item(), item('sigma')];
  const asked = [];
  const stores = vm.runInNewContext(`${fs.readFileSync(path.join(PROTO, 'pins.js'), 'utf8')}\n({ hiddenStore })`, {
    HOSTED: false, canLive: true, window: { addEventListener: () => {} }, localStorage: { getItem: () => null, setItem: () => {} },
    live: { hiddenList: async () => ({ rev: 0, hidden: marks }), hiddenChange: async (c) => { asked.push(c); marks = marks.filter((m) => (m.machine || null) !== (c.machine || null)); return { rev: asked.length, hidden: marks }; } },
  });
  await stores.hiddenStore.load();
  const w = world();
  Object.assign(w.ctx, stores);
  assert.equal(vm.runInNewContext(`${constLine('hiddenHere')}\nhiddenHere()`, w.ctx), 1, 'one message');
  await w.setHidden('k1', 'b', 5, false, 'reply');
  assert.deepEqual(plain(asked), [{ op: 'unhide', key: 'k1' }, { op: 'unhide', key: 'k1', machine: 'sigma' }]);
  assert.equal(stores.hiddenStore.has('k1', 'sigma'), false);
});

test('the builder pastes machines.js into every mode of the page, once', () => {
  const module = fs.readFileSync(path.join(PROTO, 'machines.js'), 'utf8');
  for (const mode of ['local', 'live', 'hosted']) {
    const text = built(mode);
    assert.equal(text.split(module).length - 1, 1, `${mode}: the module is in the page once`);
    assert.equal(text.includes('/*__MACHINES__*/'), false, `${mode}: no slot is left empty`);
  }
});

// ------------------------------------------------------------------------------------------------------------------------------------------ slice S3: send, files, kept things

test('a Send whose outcome is not known says so, and one that had landed says when; every message gets an id the far node can recognise', () => {
  assert.equal(machines.unconfirmed(block(), theirs), 'Not confirmed: sigma-1 did not answer. It may have been sent.');
  assert.equal(machines.alreadySent(block(), theirs, AT), `Already sent at ${hhmm(AT)}: the first try reached sigma-1. Nothing was typed again.`);
  assert.equal(machines.alreadySent(block(), theirs), 'Already sent: the first try reached sigma-1. Nothing was typed again.');
  const ids = new Set(Array.from({ length: 200 }, () => machines.newSendId()));
  assert.equal(ids.size, 200, 'one for each message');
  for (const id of ids) assert.match(id, /^[0-9A-Za-z_-]{16,64}$/, 'the shape the far node\'s ledger takes');
});

test('stars and pins of another machine\'s session say why they cannot change while that machine does not answer or cannot keep them', () => {
  assert.equal(machines.keptReason(block(), mine, 'a star'), '');
  assert.equal(machines.keptReason(block(), theirs, 'a star'), '');
  assert.equal(machines.keptReason(block({ status: 'down', since: AT }), theirs, 'a star'), `sigma-1 is not reachable since ${hhmm(AT)}, so a star cannot change now.`);
  assert.match(machines.keptReason(block({ status: 'needs_update' }), theirs, 'a pin'), /needs an update before a pin can change there/);
  assert.match(machines.keptReason(block({ caps: ['send'] }), theirs, 'a pin'), /older than this one and cannot keep a pin yet/);
});

test('a file id names its machine, and a file of a machine that does not answer says so: never a file of the same path here', () => {
  assert.equal(machines.idMachine('sigma.0123456789'), 'sigma');
  for (const own of ['0123456789', '', undefined, null, 'sigma.012345678', 'Sigma.0123456789', 'sigma.0123456789x', 'a.b.0123456789']) assert.equal(machines.idMachine(own), null, String(own));
  assert.equal(machines.docMachine({ id: 'sigma.0123456789' }), 'sigma');
  assert.equal(machines.docMachine({ id: '0123456789', machine: 'sigma' }), 'sigma', 'a file chosen in a folder says it too');
  assert.equal(machines.docMachine({ id: '0123456789' }), null);
  assert.equal(machines.docMachine(null), null);
  assert.equal(machines.filesReason(block(), 'sigma'), '');
  assert.equal(machines.filesReason(block({ status: 'down', since: AT }), 'sigma'), `This file is on sigma-1, which is not reachable since ${hhmm(AT)}.`);
  assert.match(machines.filesReason(block({ status: 'needs_update' }), 'sigma'), /needs an update before its files can be opened/);
  assert.match(machines.filesReason(block({ caps: ['send'] }), 'sigma'), /cannot open its files yet/);
});

test('the @ list shows the stand-in of a session on another machine as name@machine, marks the match wherever it falls, and a pick still types the registered name', () => {
  const row = { name: 'sigma.docs', harness: 'bridge', live: true, pending: 0 };
  assert.deepEqual(plain(machines.mentionRow(block(), row)), { name: 'docs', machine: 'sigma', label: 'sigma-1' });
  for (const other of [{ ...row, harness: 'claude' }, { name: 'docs', harness: 'bridge' }, { name: 'mac.docs', harness: 'bridge' }, { name: 'ghost.docs', harness: 'bridge' }, { name: '.docs', harness: 'bridge' }, null]) assert.equal(machines.mentionRow(block(), other), null, JSON.stringify(other));
  assert.equal(machines.mentionRow(undefined, row), null);
  const found = machines.mentionRow(block(), row);
  const text = (pieces) => pieces.map((p) => (p.hit ? `[${p.text}]` : p.text)).join('');
  assert.equal(text(plain(machines.mentionParts({ ...row, from: 6, to: 8 }, found))), '[do]cs@sigma', 'a match in the name');
  assert.equal(text(plain(machines.mentionParts({ ...row, from: 0, to: 3 }, found))), 'docs@[sig]ma', 'a match in the machine');
  assert.equal(text(plain(machines.mentionParts({ ...row, from: 4, to: 8 }, found))), '[do]cs@sigm[a]', 'a match that runs across the dot marks what it covers on each side');
  assert.equal(text(plain(machines.mentionParts({ ...row, from: 0, to: 0 }, found))), 'docs@sigma', 'nothing typed: nothing marked');
});

// What a Send, a photo and a permission answer of the page carry is run in peerpage.test.js.
test('the page offers Retry for the session whose Send is not known, only while nothing else is on its way, and the button retries', () => {
  let hidden, clicked;
  const retryDock = () => {};
  const ctx = {
    dock: () => ({ addEventListener: (type, run) => { clicked = [type, run]; } }), dom: { hidden: (el, value) => { hidden = value; } },
    keptSends: new Map([['far', { sid: 'b' }]]), link: { result: { retry: 'far' }, sending: false }, session: { id: 'b' }, held: false, retryDock,
  };
  const shown = () => { vm.runInNewContext(cut('\n    const retry = dock("retry"), again =', '!link.sending));'), { ...ctx }); return !hidden; };
  assert.equal(shown(), true);
  ctx.held = true;
  assert.equal(shown(), false, 'a message is waiting out its Undo window');
  Object.assign(ctx, { held: false, link: { result: { retry: 'far' }, sending: true } });
  assert.equal(shown(), false, 'a send is on its way');
  Object.assign(ctx, { link: { result: { retry: 'far' }, sending: false }, session: { id: 'a' } });
  assert.equal(shown(), false, 'another session');
  Object.assign(ctx, { link: { result: { ok: true } }, session: { id: 'b' } });
  assert.equal(shown(), false, 'nothing to retry');
  vm.runInNewContext(cut('\n  dock("retry").addEventListener(', ';\n'), { ...ctx });
  assert.deepEqual([clicked[0], clicked[1] === retryDock], ['click', true]);
});

test('the @ list names the session of another machine as name@machine', () => {
  const element = () => ({ dataset: {}, style: {}, attrs: {}, children: [], textContent: '', setAttribute(key, value) { this.attrs[key] = value; }, append(...c) { this.children.push(...c); } });
  const list = element();
  const ctx = {
    machines: raw, data: { machines: block() }, reg: { rows: [{ name: 'sigma.docs', harness: 'bridge', live: true, from: 0, to: 0 }] }, readerMention: { rank: (rows) => rows }, token: { query: '' }, active: 0, shown: [],
    document: { createElement: element }, list, counter: {}, foot: { offsetHeight: 0 }, sr: {}, pop: {}, box: { setAttribute() {}, parentElement: { getBoundingClientRect: () => ({ top: 500 }) } }, mark: () => {},
  };
  vm.runInNewContext(`${cut('\n    function paint() {', '\n    }\n')}\npaint()`, ctx);
  const [, name, tag] = list.children[0].children;
  assert.equal(list.children[0].attrs['aria-label'], 'docs on sigma-1, live');
  assert.equal(name.children.map((piece) => (typeof piece === 'string' ? piece : piece.textContent)).join(''), 'docs@sigma');
  assert.equal(tag.textContent, 'sigma-1 · live');
});

test('a file opened from another machine shows that machine\'s folder, and offers no editor here', () => {
  const read = [];
  const ctx = {
    machines: raw, docView: { forDoc: null, machine: null, path: '', listing: null }, state: { doc: 1 }, doc: { id: 'sigma.0123456789', dir: '/x/notes' },
    docfiles: { folderOf: (d) => d.dir }, findReset: () => {}, browseLoad: (path) => read.push([path, ctx.docView.machine]),
  };
  const follow = () => vm.runInNewContext(cut('\n    if (docView.forDoc !== state.doc) {', '\n    }\n'), ctx);
  follow();
  Object.assign(ctx, { state: { doc: 2 }, doc: { id: '0123456789', dir: '/x/notes' } });
  follow();
  assert.deepEqual(read, [['/x/notes', 'sigma'], ['/x/notes', null]], 'each folder is read from its file\'s machine, also when the two have one path');

  const button = (d, other = {}) => vm.runInNewContext(`${cut('\n    const edit = framed0(d)', ';\n')}\nedit`, { machines: raw, d, canLive: true, framed0: () => false, $: (tag, cls, text) => ({ tag, cls, text }), ...other });
  const local = { id: '0123456789', path: '/x/notes/plan.md' };
  assert.equal(button({ id: 'sigma.0123456789', path: '/x/notes/plan.md' }), null);
  assert.equal(button(local).text, 'Open in editor');
  assert.equal(button(local, { framed0: () => true }), null, 'a page or a picture');
  assert.equal(button({ id: '0123456789' }), null, 'a file with no path');
  assert.equal(button(local, { canLive: false }), null, 'a copy with no files of its own');
});

test('the Folder view follows a file of another machine to that machine: its folders, its search and its pins', () => {
  const asked = [];
  const waits = (op) => (...args) => { asked.push([op, args[0], args.at(-1)]); return new Promise(() => {}); };
  const far = { id: 'sigma.0123456789', path: '/x/notes/plan.md' };
  const open = (list, at) => {
    asked.length = 0;
    const ctx = {
      machines: raw, data: { machines: list, documents: { [far.id]: far } }, state: { doc: far.id }, docView: { folder: true, forDoc: null, machine: null, path: at, listing: null, ask: 0 },
      docFind: { q: 'plan', ask: 0 }, docList: {}, live: { dirList: waits('list'), dirFind: waits('find') }, AbortController, findReset: () => {}, pinsLoad: () => {},
      folderPins: { loaded: true, pins: [{ path: '/mine' }, { path: '/theirs', machine: 'sigma' }] },
      docfiles: vm.runInNewContext(`${fs.readFileSync(path.join(PROTO, 'docfiles.js'), 'utf8')}\ndocfiles`, {}),
    };
    const source = [fn('browseLoad'), fn('findRun'), constLine('searchFolder'), constLine('folderPinsHere'), `${cut('\n  function paintBrowse(shell) {', 'pinsLoad();\n')}}`].join('\n');
    const run = vm.runInNewContext(`${source}\n({ paintBrowse, findRun, folderPinsHere })`, ctx);
    run.paintBrowse({});
    run.findRun();
    return { machine: ctx.docView.machine, path: ctx.docView.path, pins: plain(run.folderPinsHere().map((p) => p.path)), asked: [...asked] };
  };
  assert.deepEqual(open(block(), '/mac/work'), { machine: 'sigma', path: '/x/notes', pins: ['/theirs'], asked: [['list', '/x/notes', 'sigma'], ['find', '/x/notes', 'sigma']] });
});

test('the page names the machine of a folder, a search and a file chosen there, and offers the machines to browse', async () => {
  const asked = [];
  const waits = (op) => (...args) => { asked.push([op, ...args]); return new Promise(() => {}); };
  const element = (tag) => ({ tag, dataset: {}, options: [], append(o) { this.options.push(o); }, setAttribute() {}, addEventListener() {} });
  const ctx = {
    machines: raw, data: { machines: block(), sessions: [{ id: 'a' }] }, state: { session: 0 }, docView: { machine: 'sigma', ask: 0 }, docFind: { q: 'plan', ask: 0 }, docList: {},
    live: { dirList: waits('list'), dirFind: waits('find'), dirOpen: waits('open') }, docfiles: { findInput: (text) => ({ text, run: true }) }, searchFolder: () => '/x', AbortController,
    $: element, document: { createComment: () => ({ tag: 'comment' }) },
  };
  const run = vm.runInNewContext(`${['browseLoad', 'browseOpen', 'findRun', 'machineSwitch'].map(fn).join('\n')}\n({ browseLoad, browseOpen, findRun, machineSwitch })`, ctx);
  run.browseLoad('/x');
  run.findRun();
  run.browseOpen({ path: '/x/plan.md' });
  assert.deepEqual(asked.map(([op, ...args]) => [op, args[0], args.at(-1)]), [['list', '/x', 'sigma'], ['find', '/x', 'sigma'], ['open', '/x/plan.md', 'sigma']]);
  assert.deepEqual(run.machineSwitch({}).options.map((o) => o.value), ['', 'sigma'], 'this machine and each linked one');
  ctx.data.machines = [block()[0]];
  assert.equal(run.machineSwitch({}).tag, 'comment', 'no links: no switcher is drawn');
});

test('live.js and pins.js pass the machine on: the send id and machine of a Send, the machine of a photo, a folder, a search, a star and a pin', async () => {
  const bodies = [];
  class FakeReader { readAsDataURL() { this.result = 'data:image/png;base64,AAAA'; setImmediate(() => this.onload()); } }
  const live = vm.runInNewContext(`${fs.readFileSync(path.join(PROTO, 'live.js'), 'utf8')}\nlive`, {
    document: { querySelector: () => ({ content: 'a'.repeat(64) }), activeElement: null, addEventListener: () => {} },
    location: { hostname: 'localhost', protocol: 'http:' }, FileReader: FakeReader,
    fetch: async (url, options) => { bodies.push(JSON.parse(options.body)); return { status: 200, ok: true, json: async () => ({ status: 'ok' }) }; },
  });
  await live.send('s1', 'hi', [], { machine: 'sigma', sendId: 'send-0000000000000001' });
  await live.upload({}, 'a.png', 'sigma');
  await live.dirList('/x', 'sigma');
  await live.dirOpen('/x/a.md', 'sigma');
  await live.dirFind('/x', 'a', null, 'sigma');
  await live.dirList('/x');
  assert.deepEqual(bodies.map((b) => b.machine), ['sigma', 'sigma', 'sigma', 'sigma', 'sigma', undefined]);
  assert.equal(bodies[0].send_id, 'send-0000000000000001');
  await live.upload({ name: 'b.png' });
  assert.equal(bodies.at(-1).name, 'b.png', 'a photo with no name given goes under the file\'s own');

  const changes = [];
  let kept = null;
  const change = async (c) => { changes.push({ ...c, held: kept.all().map((item) => item.machine) }); return { rev: changes.length, pins: c.op === 'pin' ? [{ key: c.key, conv: c.conv, machine: c.machine }] : [], stars: [] }; };
  const stores = vm.runInNewContext(`${fs.readFileSync(path.join(PROTO, 'pins.js'), 'utf8')}\n({ pins, stars })`, {
    HOSTED: false, canLive: true, window: { addEventListener: () => {} }, localStorage: { getItem: () => null, setItem: () => {} },
    live: { pinsList: async () => ({ rev: 0, pins: [] }), pinsChange: change, starsList: async () => ({ rev: 0, stars: [] }), starsChange: change },
  });
  await stores.pins.load();
  await stores.stars.load();
  kept = stores.pins;
  await stores.pins.toggle('k:reply', 'b', 5, undefined, 'sigma');
  await stores.pins.toggle('k:reply', 'b', 5);
  kept = stores.stars;
  await stores.stars.toggle('b', { machine: 'sigma' });
  assert.deepEqual(changes.map((c) => [c.op, c.machine]), [['pin', 'sigma'], ['unpin', 'sigma'], ['star', 'sigma']], 'an unpin names the machine the pin is kept on');
  assert.deepEqual(plain(changes[2].held), ['sigma'], 'the star the page shows while it is saved is that machine\'s');

  const address = vm.runInNewContext(`${fs.readFileSync(path.join(PROTO, 'address.js'), 'utf8')}\naddress`, { URL });
  assert.equal(address.parse('#s=abcdef12&d=sigma.0123456789').doc, 'sigma.0123456789', 'an address names a file of another machine by its qualified id');
});

test('the cap on stars counts the list of the machine the new one is kept on, not the merged list', async () => {
  const star = (n, machine) => ({ conv: `${machine || 'own'}-${n}`, starred: 1, ...(machine ? { machine } : {}) });
  const load = async (own, far) => {
    const saved = [...Array.from({ length: own }, (_, n) => star(n)), ...Array.from({ length: far }, (_, n) => star(n, 'sigma'))];
    const stores = vm.runInNewContext(`${fs.readFileSync(path.join(PROTO, 'pins.js'), 'utf8')}\n({ stars })`, {
      HOSTED: false, canLive: true, window: { addEventListener: () => {} }, localStorage: { getItem: () => null, setItem: () => {} },
      live: { starsList: async () => ({ rev: 0, stars: saved }), starsChange: async (c) => ({ rev: 1, stars: [...saved, star(c.conv, c.machine)] }) },
    });
    await stores.stars.load();
    return stores.stars;
  };
  await (await load(150, 50)).toggle('new');
  await (await load(200, 0)).toggle('new', { machine: 'sigma' });
  await assert.rejects((await load(200, 0)).toggle('new'), /There are 200 stars already/);
  await assert.rejects((await load(0, 200)).toggle('new', { machine: 'sigma' }), /There are 200 stars already/);
});

test('a comment on a file of another machine than the session it goes to names the file\'s machine, so the agent does not take its own file of that path for it', () => {
  const list = block();
  const pointer = vm.runInNewContext(`${fs.readFileSync(path.join(PROTO, 'docbatch.js'), 'utf8')}\n${/\n  const docPointer = [^\n]+\n/.exec(page)[0]}\ndocPointer`, { live: { clip: (text) => text } });
  const d = { dir: '~/notes', name: 'plan.md' };
  const said = (s, fileMachine) => pointer(d, '', '', d.name, machines.fileOn(list, s, fileMachine));
  assert.equal(said(mine, 'sigma'), 'Re the file ~/notes/plan.md (on sigma-1): ', 'a file of sigma, told to a session of this machine');
  assert.equal(said(theirs, null), 'Re the file ~/notes/plan.md (on The Mac): ', 'a file of this machine, told to a session of sigma');
  assert.equal(said(mine, null), 'Re the file ~/notes/plan.md: ');
  assert.equal(said(theirs, 'sigma'), 'Re the file ~/notes/plan.md: ', 'the session\'s own machine needs no name');
  const target = vm.runInNewContext(`${cut('\n    const target = (passage, section, name) =>', '});\n')}\ntarget`,
    { machines: raw, data: { machines: list }, session: mine, d: { ...d, id: 'sigma.0123456789' }, docPointer: pointer, paneName: () => 'alpha' });
  assert.equal(target('', '').pointer(''), 'Re the file ~/notes/plan.md (on sigma-1): ', 'a comment made on the page goes through it');
  assert.equal(target('', 'Goals', 'other.html').pointer('these words'), 'Re the file ~/notes/other.html (on sigma-1), section "Goals", the part "these words": ');
});

test('a leader\'s By task list takes the files no conversation named from this machine only', () => {
  const dir = '~/firstmate/data/task-1';
  const documents = {
    '0123456789': { id: '0123456789', dir, mtime: 1 },
    'sigma.0123456789': { id: 'sigma.0123456789', machine: 'sigma', dir, mtime: 2 },
    'sigma.abcdef0123': { id: 'sigma.abcdef0123', dir, mtime: 3 },
  };
  const taskDocuments = vm.runInNewContext(`${fn('sessionDocuments')}\n${fn('taskDocuments')}\ntaskDocuments`, { machines: raw, data: { documents } });
  assert.deepEqual(plain(taskDocuments({ leader: { dir: '~/firstmate' }, exchanges: [] }).map((e) => e.id)), ['0123456789']);
});

test('an ask of a machine that does not answer cannot be answered from here, and its card says why', () => {
  assert.equal(machines.askAway(block(), 'sigma'), '');
  assert.equal(machines.askAway(block({ status: 'down', since: AT }), 'sigma'), `sigma-1 is not reachable since ${hhmm(AT)}, so this cannot be answered now.`);
  assert.equal(machines.askAway(block({ status: 'needs_update' }), 'sigma'), 'sigma-1 needs an update before this can be answered from here.');
  const element = (tag, cls, text) => ({ tag, cls, textContent: text || '', dataset: {}, children: [], append(...c) { this.children.push(...c); }, prepend(...c) { this.children.unshift(...c); }, setAttribute() {}, addEventListener() {} });
  const card = (sigma) => {
    const ctx = { machines: raw, data: { machines: block(sigma) }, $: element, askTitle: (tool) => tool, askFields: () => [], fmtTime: () => '14:02', askHold: { meta: () => null, active: () => false }, perm: { write: true, sending: new Set(), errors: new Map() } };
    const all = (node) => [node, ...(node.children || []).flatMap(all)];
    return all(vm.runInNewContext(`${fn('askCard')}\naskCard`, ctx)({ id: 'p1', tool: 'Bash', state: 'open', machine: 'sigma' }));
  };
  const offered = (nodes) => nodes.filter((n) => n.tag === 'button').map((n) => n.textContent);
  assert.deepEqual(offered(card()), ['Allow once', 'Deny']);
  const away = card({ status: 'down', since: AT });
  assert.deepEqual(offered(away), []);
  assert.ok(away.some((n) => n.textContent === `sigma-1 is not reachable since ${hhmm(AT)}, so this cannot be answered now.`), 'and says why');
});

test('a file a conversation lists is found by its path even when it joins the page\'s documents after an earlier look', async () => {
  // The lite page adds a loaded conversation's documents into the object it already has (hosted.js adopt), so the object stays the same one.
  const data = { documents: { aaaaaaaaaa: { id: 'aaaaaaaaaa', path: '/home/user/here.md' } } };
  const ctx = { machines: raw, data, queueMicrotask };
  const documentOfPath = vm.runInNewContext(`${constLine('pathIndex')}\n${fn('documentOfPath')}\ndocumentOfPath`, ctx);
  assert.equal(documentOfPath('/home/user/here.md').id, 'aaaaaaaaaa');
  assert.equal(documentOfPath('/home/user/plan.md', 'sigma'), null);
  await null;   // the drawing pass that looked is over
  data.documents['sigma.0123456789'] = { id: 'sigma.0123456789', path: '/home/user/plan.md', machine: 'sigma' };
  assert.equal(documentOfPath('/home/user/plan.md', 'sigma')?.id, 'sigma.0123456789');
  assert.equal(documentOfPath('/home/user/plan.md'), null, 'the path of sigma\'s file is still no file here');
});
