'use strict';

// Tests for the hosted shell's loader (prototype/hosted.js). Run from the repo root:
//   node --test setup/transcript-reader/hosted.test.js
// The file runs in a sandbox with a fake fetch, page and clock, as the shell's script would run it.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const SOURCE = fs.readFileSync(path.join(__dirname, 'prototype', 'hosted.js'), 'utf8');
const TOKEN = 'a'.repeat(64);
// Values made inside the sandbox have its own Array and Object, which deepStrictEqual tells apart from ours.
const plain = (value) => JSON.parse(JSON.stringify(value));

// A sandboxed hosted.js. objects: path -> JSON value (or a status number); token: the page's meta tag.
function load({ objects = {}, token = TOKEN, hidden = false, posted = { status: 200, body: { status: 'ok' } } } = {}) {
  const calls = [];
  const posts = [];
  const timers = [];
  const listeners = {};
  const storage = new Map();
  let reloads = 0;
  const page = {
    hidden,
    querySelector: (selector) => (selector === 'meta[name="reader-token"]' ? { content: token } : null),
    addEventListener: (name, fn) => { (listeners[name] = listeners[name] || []).push(fn); },
  };
  const fetch = async (url, options) => {
    if (options && options.method === 'POST') {
      posts.push({ url, options, body: JSON.parse(options.body) });
      return { ok: posted.status < 400, status: posted.status, json: async () => { if (posted.body === undefined) throw new Error('no body'); return posted.body; } };
    }
    calls.push({ url, options });
    const value = objects[url];
    if (value === undefined) return { ok: false, status: 404, json: async () => ({}) };
    if (typeof value === 'number') return { ok: value < 400, status: value, json: async () => ({}) };
    if (value && value.response) {   // { status, headers, body }: an answer with headers, as a node's route for another machine's conversation sends it
      const { status = 200, headers: sent = {}, body = {} } = value.response;
      return { ok: status < 400, status, headers: { get: (name) => (name in sent ? sent[name] : null) }, json: async () => JSON.parse(JSON.stringify(body)) };
    }
    return { ok: true, status: 200, json: async () => JSON.parse(JSON.stringify(value)) };
  };
  const sandbox = {
    document: page, fetch, Date, JSON, Map, Promise, Object, Number, String, Error, crypto: globalThis.crypto, TextEncoder,
    setInterval: (fn, ms) => { timers.push({ fn, ms }); return timers.length; },
    sessionStorage: { getItem: (key) => storage.get(key) || null, setItem: (key, value) => storage.set(key, value) },
    location: { reload: () => { reloads += 1; } },
  };
  vm.createContext(sandbox);
  const hosted = vm.runInContext(SOURCE + '\nhosted;', sandbox);
  return { hosted, calls, posts, timers, listeners, page, reloads: () => reloads };
}

const INDEX = {
  as_of: 1000, since: 500, homes: ['main'], template: 'abc', summaries: [],
  stars: [{ conv: 'a', starred: 700 }],
  conversations: [
    { id: 'a', ids: ['a'], home: 'main', object: 's/a.json', stamp: 's1', last: 900, needs: 1 },
    { id: 'b', ids: ['b'], home: 'main', object: 's/b.json', stamp: 's2', last: 800, needs: 0 },
  ],
  documents: { d1: { id: 'd1', name: 'notes.md', dir: '~/x', mtime: 1, object: 'd/d1.json', stamp: 'd1s' } },
  weeks: {
    '2026-W40': { object: 'f/2026-W40.json', stamp: 'w40', from: 100, to: 400, events: 1, open: 1 },
    '2026-W41': { object: 'f/2026-W41.json', stamp: 'w41', from: 410, to: 480, events: 1, open: 0 },
    '2026-W42': { object: 'f/2026-W42.json', stamp: 'w42', from: 490, to: 990, events: 2, open: 0 },
  },
};

const OBJECTS = {
  'index.json': INDEX,
  's/a.json': { id: 'a', exchanges: [{ at: 900, input: 'hi' }] },
  's/b.json': { id: 'b', exchanges: [] },
  'd/d1.json': { id: 'd1', text: '# Notes' },
  'f/2026-W40.json': { events: [{ at: 100, open: true }] },
  'f/2026-W41.json': { events: [{ at: 410 }] },
  'f/2026-W42.json': { events: [{ at: 490 }, { at: 990 }] },
};

test('the index and every object are fetched with the token the server wrote into the shell', async () => {
  const { hosted, calls } = load({ objects: OBJECTS });
  const data = hosted.data(await hosted.index(), null);
  await hosted.conversation(data.sessions[0]);
  assert.deepEqual(calls.map((c) => c.url), ['index.json', 's/a.json']);
  for (const call of calls) {
    assert.equal(call.options.cache, 'no-store');
    assert.equal(call.options.headers['x-transcript-reader-token'], TOKEN);
    assert.equal(call.options.headers['x-transcript-reader-machines'], '1', 'without it a conversation of another machine comes with no files');
  }
});

test('a shell on a static host, with the token tag unfilled, sends no token', async () => {
  const { hosted, calls } = load({ objects: OBJECTS, token: '__READER_TOKEN__' });
  await hosted.index();
  assert.deepEqual(Object.keys(calls[0].options.headers), []);
});

test('an index built without the fleet timeline says so, and one that says nothing keeps it', async () => {
  const { hosted } = load({ objects: OBJECTS });
  assert.equal(hosted.data(INDEX, null).fleet_timeline, true);
  const off = hosted.data({ ...INDEX, weeks: {}, fleet_timeline: false }, null);
  assert.equal(off.fleet_timeline, false);
  assert.deepEqual(await hosted.fleet(off), []);
});

test('the list comes from the index with no turns, which load one conversation at a time', async () => {
  const { hosted, calls } = load({ objects: OBJECTS });
  const data = hosted.data(INDEX, null);
  assert.equal(data.generated, 1000);
  assert.equal(data.since, 500);
  assert.deepEqual(data.sessions.map((s) => [s.id, s.exchanges]), [['a', null], ['b', null]]);
  assert.equal(data.documents.d1.text, null);
  assert.equal(data.fleet, null);
  const session = await hosted.conversation(data.sessions[1]);
  assert.deepEqual(session.exchanges, []);
  assert.equal(data.sessions[0].exchanges, null);
  assert.deepEqual(calls.map((c) => c.url), ['s/b.json']);
});

test('the hosted data carries the stars the copy was built with', () => {
  const { hosted } = load();
  assert.deepEqual(hosted.data(INDEX, null).stars, [{ conv: 'a', starred: 700 }]);
});

test('an object is fetched once per stamp, even when asked for twice at once', async () => {
  const { hosted, calls } = load({ objects: OBJECTS });
  const one = hosted.data(INDEX, null), two = hosted.data(INDEX, null);
  await Promise.all([hosted.conversation(one.sessions[0]), hosted.conversation(two.sessions[0])]);
  assert.equal(calls.filter((c) => c.url === 's/a.json').length, 1);
  assert.deepEqual(two.sessions[0].exchanges, [{ at: 900, input: 'hi' }]);
});

test('a conversation that gets a new stamp with every build is held once, not once per build (the page of a Watch column grew a web process to 8.5 GB)', async () => {
  const { hosted, calls } = load({ objects: OBJECTS });
  let data = hosted.data(INDEX, null);
  await hosted.conversation(data.sessions[0]);
  await hosted.conversation(data.sessions[1]);
  assert.equal(hosted.held(), 2);
  for (let build = 1; build <= 60; build += 1) {
    const index = { ...INDEX, as_of: 1000 + build, conversations: [{ ...INDEX.conversations[0], stamp: `s1-${build}` }, INDEX.conversations[1]] };
    data = hosted.data(index, data);
    await hosted.conversation(data.sessions[0]);
  }
  assert.equal(hosted.held(), 2, 'one entry per object, whatever the number of stamps it has had');
  assert.equal(calls.filter((c) => c.url === 's/a.json').length, 61, 'each stamp was fetched once');
  assert.equal(calls.filter((c) => c.url === 's/b.json').length, 1, 'the conversation that did not change was not fetched again');
  // The page is back on an older stamp (a late answer): it asks again, and still holds one entry for the object.
  await hosted.conversation(hosted.data({ ...INDEX, conversations: [{ ...INDEX.conversations[0], stamp: 's1-5' }] }, null).sessions[0]);
  assert.equal(hosted.held(), 2);
});

test('a failed load of the newest stamp is forgotten, so the next ask tries again, and a newer stamp is not forgotten with it', async () => {
  const { hosted, calls } = load({ objects: { ...OBJECTS, 's/a.json': 500 } });
  const first = hosted.data(INDEX, null);
  await assert.rejects(hosted.conversation(first.sessions[0]));
  assert.equal(hosted.held(), 0);
  await assert.rejects(hosted.conversation(hosted.data(INDEX, null).sessions[0]));
  assert.equal(calls.filter((c) => c.url === 's/a.json').length, 2, 'asked again');
});

test('a newer index keeps what is loaded while its stamp is the same, and drops what changed', async () => {
  const { hosted, calls } = load({ objects: OBJECTS });
  const first = hosted.data(INDEX, null);
  await hosted.conversation(first.sessions[0]);
  await hosted.conversation(first.sessions[1]);
  await hosted.documentText(first.documents.d1);
  await hosted.fleet(first);
  const newer = { ...INDEX, as_of: 1060, conversations: [{ ...INDEX.conversations[0], stamp: 's1b' }, INDEX.conversations[1]] };
  const next = hosted.data(newer, first);
  assert.equal(next.sessions[0].exchanges, null, 'its stamp changed');
  assert.deepEqual(next.sessions[1].exchanges, []);
  assert.equal(next.documents.d1.text, '# Notes');
  assert.equal(next.fleet, first.fleet, 'no week changed');
  calls.length = 0;
  await hosted.conversation(next.sessions[0]);
  assert.deepEqual(calls.map((c) => c.url), ['s/a.json']);
  const weekChanged = hosted.data({ ...newer, weeks: { ...INDEX.weeks, '2026-W42': { ...INDEX.weeks['2026-W42'], stamp: 'w42b' } } }, next);
  assert.equal(weekChanged.fleet, null);
});

test('the timeline loads the weeks reaching into its window and older weeks with open items, in order', async () => {
  const { hosted, calls } = load({ objects: OBJECTS });
  const data = hosted.data(INDEX, null);
  assert.deepEqual(hosted.weeks(data), ['2026-W40', '2026-W42']);
  const events = await hosted.fleet(data);
  assert.deepEqual(events.map((e) => e.at), [100, 490, 990]);
  assert.deepEqual(calls.map((c) => c.url).sort(), ['f/2026-W40.json', 'f/2026-W42.json']);
  await hosted.fleet(data);
  assert.equal(calls.length, 2, 'loaded once');
});

test('a document loads its text on demand', async () => {
  const { hosted } = load({ objects: OBJECTS });
  const data = hosted.data(INDEX, null);
  await hosted.documentText(data.documents.d1);
  assert.equal(data.documents.d1.text, '# Notes');
});

test('an image document loads its bytes on demand as its text, and one the copy left out has no object to load', async () => {
  const index = { ...INDEX, documents: {
    ...INDEX.documents,
    i1: { id: 'i1', name: 'shot.png', dir: '~/x', mtime: 1, kind: 'image', mime: 'image/png', size: 3, object: 'd/i1.json', stamp: 'i1s' },
    i2: { id: 'i2', name: 'big.png', dir: '~/x', mtime: 1, kind: 'image', mime: 'image/png', size: 3000000, left_out: 'over the 2 MB the copy carries for one image' },
  } };
  const { hosted, calls } = load({ objects: { ...OBJECTS, 'd/i1.json': { id: 'i1', kind: 'image', mime: 'image/png', text: 'AAEC' } } });
  const data = hosted.data(index, null);
  assert.equal(data.documents.i1.text, null, 'not loaded until the picture is opened');
  assert.equal(data.documents.i2.text, '', 'nothing to load: the page says why it is not shown');
  await hosted.documentText(data.documents.i1);
  assert.equal(data.documents.i1.text, 'AAEC');
  assert.equal(data.documents.i1.mime, 'image/png');
  assert.deepEqual(calls.map((c) => c.url), ['d/i1.json']);
  assert.equal(data.documents.i2.left_out, 'over the 2 MB the copy carries for one image');
});

// The lite page (out/live/, build_prototype.write_live) uses the same loader: its index names no documents, and each conversation's object lists
// the files it names, without their text.
const LITE_INDEX = {
  as_of: 2000, since: 1500, homes: ['main'], template: 'lite', summaries: [], stars: [], documents: {}, weeks: {}, fleet_timeline: false,
  closed: [{ id: 'z', label: 'old pane', at: 1200 }],
  conversations: [
    { id: 'a', ids: ['a'], home: 'main', object: 's/a.json', stamp: 's1', last: 1900, needs: 1, pane: { label: 'alpha', live: true, status: 'idle' } },
    { id: 'b', ids: ['b'], home: 'main', object: 's/b.json', stamp: 's2', last: 1800, needs: 0 },
  ],
};
const LITE_DOCS = { md1: { id: 'md1', name: 'notes.md', path: '/x/notes.md', dir: '~/x', mention: 'notes.md', mtime: 5, lazy: true }, im1: { id: 'im1', name: 'shot.png', path: '/x/shot.png', dir: '~/x', mention: 'shot.png', mtime: 6, kind: 'image', size: 9 } };
const LITE_OBJECTS = {
  'index.json': LITE_INDEX,
  's/a.json': { id: 'a', exchanges: [{ at: 1900, input: 'hi', documents: ['md1', 'im1'] }], documents: LITE_DOCS },
  's/b.json': { id: 'b', exchanges: [], documents: {} },
};

test('the lite page: a conversation brings the files it names, which join the page\'s documents as records without text', async () => {
  const { hosted, calls } = load({ objects: LITE_OBJECTS });
  const data = hosted.data(await hosted.index(), null);
  assert.deepEqual(Object.keys(data.documents), [], 'the index names none');
  assert.equal(data.fleet_timeline, false);
  assert.deepEqual(plain(data.closed), LITE_INDEX.closed, 'the panes closed in the last two weeks, to offer under Closed panes');
  await hosted.conversation(data.sessions[0]);
  assert.deepEqual(Object.keys(data.documents).sort(), ['im1', 'md1']);
  assert.equal(data.documents.md1.lazy, true);
  assert.equal(data.documents.md1.object, undefined, 'no object to load: the page reads a markdown file through the server, as on the local page');
  assert.equal('text' in data.documents.md1, false);
  assert.equal(data.documents.im1.kind, 'image');
  assert.deepEqual(calls.map((c) => c.url), ['index.json', 's/a.json']);
});

test('the lite page: a newer index keeps a loaded conversation\'s files while its stamp is the same, and takes the new ones when it changed', async () => {
  const objects = { ...LITE_OBJECTS };
  const { hosted, calls } = load({ objects });
  const first = hosted.data(await hosted.index(), null);
  await hosted.conversation(first.sessions[0]);
  const same = hosted.data({ ...LITE_INDEX, as_of: 2060 }, first);
  assert.deepEqual(same.sessions[0].exchanges, first.sessions[0].exchanges, 'kept: its stamp is the same');
  assert.deepEqual(Object.keys(same.documents).sort(), ['im1', 'md1'], 'and its files with it');
  assert.equal(same.documents.md1 === first.documents.md1, false, 'copied, so one page\'s change to a record is not the next one\'s');
  calls.length = 0;
  const changed = hosted.data({ ...LITE_INDEX, as_of: 2120, conversations: [{ ...LITE_INDEX.conversations[0], stamp: 's1b' }, LITE_INDEX.conversations[1]] }, same);
  assert.equal(changed.sessions[0].exchanges, null);
  assert.deepEqual(Object.keys(changed.documents), [], 'until it loads again');
  objects['s/a.json'] = { id: 'a', exchanges: [], documents: { md2: { id: 'md2', name: 'more.md', lazy: true } } };
  await hosted.conversation(changed.sessions[0]);
  assert.deepEqual(Object.keys(changed.documents), ['md2']);
  assert.deepEqual(calls.map((c) => c.url), ['s/a.json']);
});

test('the lite page: the files of a conversation loaded after the index was read join the data the page holds now', async () => {
  const { hosted } = load({ objects: LITE_OBJECTS });
  const held = hosted.data(await hosted.index(), null);
  const refreshed = hosted.data({ ...LITE_INDEX, as_of: 2060 }, held);  // what a refresh makes, before it loads the conversation read
  await hosted.conversation(refreshed.sessions[0]);
  assert.deepEqual(Object.keys(refreshed.documents).sort(), ['im1', 'md1']);
});

test('an index that names no panes closed has none to offer, as the hosted copy always has', () => {
  const { hosted } = load();
  assert.deepEqual(plain(hosted.data(INDEX, null).closed), []);
});

test('an object that is not built says so, and is tried again next time', async () => {
  const objects = { ...OBJECTS };
  delete objects['s/b.json'];
  const { hosted, calls } = load({ objects });
  const data = hosted.data(INDEX, null);
  await assert.rejects(hosted.conversation(data.sessions[1]), /s\/b\.json is not built yet/);
  await assert.rejects(hosted.conversation(data.sessions[1]));
  assert.equal(calls.filter((c) => c.url === 's/b.json').length, 2);
});

// Another machine's conversations (README "One list"): the node's route for them answers 503 with x-peer-down (the sentence, percent-encoded) when that machine does not answer, and 200 with
// x-peer-cached (epoch seconds) when it gives a copy kept from before. The words and the header names are the node's contract: peerroutes.test.js holds the other end.
const FAR_INDEX = { ...INDEX, machines: [{ id: 'mac', label: 'The Mac', tier: 'private', self: true, status: 'up' }, { id: 'sigma', label: 'sigma-1', tier: 'shared', status: 'up', sessions: 1 }],
  conversations: [...INDEX.conversations, { id: 'f', ids: ['f'], home: 'main', machine: 'sigma', object: 'm/sigma/s/f.json', stamp: 'f1', last: 700, needs: 0 }] };
const FAR_SAID = 'This conversation lives on sigma-1, which is not reachable.';

test('the index brings the node\'s block of machines to the page, and an index with none (or a damaged one) gives an empty list', () => {
  const { hosted } = load();
  const data = hosted.data(FAR_INDEX, null);
  assert.deepEqual(plain(data.machines).map((m) => [m.id, m.status]), [['mac', 'up'], ['sigma', 'up']]);
  assert.equal(data.sessions.find((s) => s.id === 'f').machine, 'sigma', 'a session keeps the machine its index entry names');
  assert.deepEqual(plain(hosted.data(INDEX, null).machines), []);
  for (const damaged of ['sigma', 7, { id: 'sigma' }, null]) assert.deepEqual(plain(hosted.data({ ...INDEX, machines: damaged }, null).machines), [], JSON.stringify(damaged));
});

test('a conversation of a machine that does not answer fails with the node\'s sentence, and a failure with no such header keeps the ordinary words', async () => {
  const down = { response: { status: 503, headers: { 'x-peer-down': encodeURIComponent(FAR_SAID) } } };
  const { hosted } = load({ objects: { ...OBJECTS, 'm/sigma/s/f.json': down } });
  await assert.rejects(hosted.conversation(hosted.data(FAR_INDEX, null).sessions[2]), (error) => error.message === FAR_SAID);
  const plainFailure = load({ objects: { ...OBJECTS, 'm/sigma/s/f.json': { response: { status: 503 } } } });
  await assert.rejects(plainFailure.hosted.conversation(plainFailure.hosted.data(FAR_INDEX, null).sessions[2]), /Loading m\/sigma\/s\/f\.json failed \(503\)/);
  const garbled = load({ objects: { ...OBJECTS, 'm/sigma/s/f.json': { response: { status: 503, headers: { 'x-peer-down': '%E0%A4%A' } } } } });
  await assert.rejects(garbled.hosted.conversation(garbled.hosted.data(FAR_INDEX, null).sessions[2]), /Loading m\/sigma\/s\/f\.json failed \(503\)/, 'a header that does not decode is not shown as a sentence');
  const fine = load({ objects: { ...OBJECTS, 'm/sigma/s/f.json': { response: { status: 200, headers: { 'x-peer-down': encodeURIComponent(FAR_SAID) }, body: { id: 'f', exchanges: [] } } } } });
  assert.deepEqual((await fine.hosted.conversation(fine.hosted.data(FAR_INDEX, null).sessions[2])).exchanges, [], 'the header counts only on a failure');
});

test('a conversation the node served from what it kept says when it was fetched, one served fresh says nothing, and the time stays while the stamp does', async () => {
  const kept = { response: { status: 200, headers: { 'x-peer-cached': '1796637600' }, body: { id: 'f', exchanges: [{ at: 1, input: 'hello' }] } } };
  const { hosted } = load({ objects: { ...OBJECTS, 'm/sigma/s/f.json': kept } });
  const first = hosted.data(FAR_INDEX, null);
  const session = await hosted.conversation(first.sessions[2]);
  assert.equal(session.cachedAt, 1796637600);
  assert.equal(session.exchanges[0].input, 'hello');
  assert.equal(hosted.data({ ...FAR_INDEX, as_of: 1060 }, first).sessions[2].cachedAt, 1796637600, 'a newer index with the same stamp keeps it');
  const changed = { ...FAR_INDEX, conversations: FAR_INDEX.conversations.map((c) => (c.id === 'f' ? { ...c, stamp: 'f2' } : c)) };
  assert.equal(hosted.data(changed, first).sessions[2].cachedAt, undefined, 'a new stamp is a new conversation: no old time');
  const fresh = load({ objects: { ...OBJECTS, 'm/sigma/s/f.json': { response: { status: 200, body: { id: 'f', exchanges: [] } } } } });
  assert.equal((await fresh.hosted.conversation(fresh.hosted.data(FAR_INDEX, null).sessions[2])).cachedAt, undefined);
  for (const bad of ['0', '-5', 'soon', '']) {
    const odd = load({ objects: { ...OBJECTS, 'm/sigma/s/f.json': { response: { status: 200, headers: { 'x-peer-cached': bad }, body: { id: 'f', exchanges: [] } } } } });
    assert.equal((await odd.hosted.conversation(odd.hosted.data(FAR_INDEX, null).sessions[2])).cachedAt, undefined, JSON.stringify(bad));
  }
});

// A machine's line in the index goes down and comes back (peers.js: status "down" with a time, then "up"), and a conversation opened while it was down is the copy the node kept. The oracle is
// the README's rule ("One list"): the note "as of" shows only while the machine does not answer, so a machine that answers again must show its current text.
const sigmaIs = (status, { stamp = 'f2', asOf = 1000 } = {}) => ({ ...FAR_INDEX, as_of: asOf,
  machines: FAR_INDEX.machines.map((m) => (m.id === 'sigma' ? { ...m, status } : m)),
  conversations: FAR_INDEX.conversations.map((c) => (c.id === 'f' ? { ...c, stamp } : c)) });
const farAnswer = (input, cachedAt) => ({ response: { status: 200, headers: cachedAt ? { 'x-peer-cached': String(cachedAt) } : {}, body: { id: 'f', exchanges: [{ at: 1, input }] } } });
const farAsks = (calls, object = 'm/sigma/s/f.json') => calls.filter((c) => c.url === object).length;
const FAR = 'm/sigma/s/f.json';

test('a conversation read from the node\'s cache while its machine was down is read again when the machine is back, though its stamp has not changed, and only then', async () => {
  const objects = { ...OBJECTS };
  const { hosted, calls } = load({ objects });
  objects[FAR] = farAnswer('the copy of f1');
  let page = hosted.data(sigmaIs('up', { stamp: 'f1' }), null);
  assert.equal((await hosted.conversation(page.sessions[2])).exchanges[0].input, 'the copy of f1', 'opened while the link is up');
  page = hosted.data(sigmaIs('up', { stamp: 'f2', asOf: 1010 }), page);
  assert.equal(page.sessions[2].exchanges, null, 'the list moved on to f2 and the conversation was not opened');
  page = hosted.data(sigmaIs('down', { stamp: 'f2', asOf: 1020 }), page);
  objects[FAR] = farAnswer('the copy of f1', 1796637600);
  const shown = await hosted.conversation(page.sessions[2]);
  assert.equal(shown.exchanges[0].input, 'the copy of f1', 'opened now: the node gives what it kept');
  assert.equal(shown.cachedAt, 1796637600);
  page = hosted.data(sigmaIs('down', { stamp: 'f2', asOf: 1030 }), page);
  assert.equal(page.sessions[2].cachedAt, 1796637600, 'the machine still does not answer: the copy stays, with its time');
  assert.equal(page.sessions[2].exchanges[0].input, 'the copy of f1');
  assert.equal(farAsks(calls), 2);
  objects[FAR] = farAnswer('the text of f2');
  page = hosted.data(sigmaIs('up', { stamp: 'f2', asOf: 1040 }), page);
  assert.equal(page.sessions[2].exchanges, null, 'the machine is back: what was kept is not carried over');
  assert.equal(page.sessions[2].cachedAt, undefined);
  const again = await hosted.conversation(page.sessions[2]);
  assert.equal(again.exchanges[0].input, 'the text of f2', 'the page asked the node again and shows what it gave');
  assert.equal(again.cachedAt, undefined, 'no "as of" time is left on it');
  assert.equal(farAsks(calls), 3);
  page = hosted.data(sigmaIs('up', { stamp: 'f2', asOf: 1050 }), page);
  assert.equal((await hosted.conversation(page.sessions[2])).exchanges[0].input, 'the text of f2');
  assert.equal(farAsks(calls), 3, 'once: the next index with the machine still up asks nothing');
});

test('a machine coming back leaves alone what was read fresh and what another machine holds, and a re-read answered from the cache again is not asked for again until the machine goes down and up once more', async () => {
  const objects = { ...OBJECTS, [FAR]: farAnswer('fresh f1'), 'm/other/s/g.json': farAnswer('other, kept', 1796637500) };
  const { hosted, calls } = load({ objects });
  const index = (sigma, { stamp = 'f1', asOf = 1000 } = {}) => {
    const base = sigmaIs(sigma, { stamp, asOf });
    return { ...base, machines: [...base.machines, { id: 'other', label: 'other-1', tier: 'shared', status: 'down', since: 990, sessions: 1 }],
      conversations: [...base.conversations, { id: 'g', ids: ['g'], home: 'main', machine: 'other', object: 'm/other/s/g.json', stamp: 'g1', last: 600, needs: 0 }] };
  };
  let page = hosted.data(index('down'), null);
  const [fresh, other] = [page.sessions[2], page.sessions[3]];
  objects[FAR] = farAnswer('fresh f1');
  await hosted.conversation(fresh);
  await hosted.conversation(other);
  assert.equal(fresh.cachedAt, undefined);
  assert.equal(other.cachedAt, 1796637500);
  page = hosted.data(index('up', { asOf: 1010 }), page);
  assert.equal(page.sessions[2].exchanges[0].input, 'fresh f1', 'read fresh while the machine did not answer: nothing to read again');
  assert.equal(page.sessions[3].exchanges[0].input, 'other, kept', 'another machine that is still down keeps its copy');
  assert.equal(page.sessions[3].cachedAt, 1796637500);
  // sigma: opened from the cache, the machine returns, and the node answers from the cache again (an object it could not fetch just now)
  page = hosted.data(index('down', { stamp: 'f2', asOf: 1020 }), page);
  objects[FAR] = farAnswer('kept f1', 1796637600);
  await hosted.conversation(page.sessions[2]);
  const asks = farAsks(calls);
  page = hosted.data(index('up', { stamp: 'f2', asOf: 1030 }), page);
  assert.equal(page.sessions[2].exchanges, null);
  assert.equal((await hosted.conversation(page.sessions[2])).cachedAt, 1796637600, 'answered from the cache again: it shows as it did');
  assert.equal(farAsks(calls), asks + 1);
  page = hosted.data(index('up', { stamp: 'f2', asOf: 1040 }), page);
  assert.equal(page.sessions[2].cachedAt, 1796637600, 'not read again on the next index: no retry while the machine stays up');
  assert.equal(farAsks(calls), asks + 1);
  objects[FAR] = farAnswer('f2 at last');
  page = hosted.data(index('down', { stamp: 'f2', asOf: 1050 }), page);
  page = hosted.data(index('up', { stamp: 'f2', asOf: 1060 }), page);
  assert.equal((await hosted.conversation(page.sessions[2])).exchanges[0].input, 'f2 at last', 'down and up again: read again');
});

test('a refused token reloads the shell once, at most once a minute', async () => {
  const { hosted, reloads } = load({ objects: { 'index.json': 403 } });
  await assert.rejects(hosted.index(), /Reconnecting/);
  await assert.rejects(hosted.index(), /reload the page/);
  assert.equal(reloads(), 1);
});

test('an index older than the heartbeat is stale', () => {
  const { hosted } = load();
  assert.equal(hosted.HEARTBEAT, 600);
  assert.equal(hosted.stale(1000, 1000 + 600), false);
  assert.equal(hosted.stale(1000, 1000 + 601), true);
});

test('the poll runs every 30 seconds while the page is visible, and when it is shown again', async () => {
  const { hosted, timers, listeners, page } = load();
  let runs = 0;
  hosted.poll(async () => { runs += 1; });
  assert.equal(runs, 0, 'not at once: the shell has just loaded the index');
  assert.equal(timers[0].ms, 30000);
  await timers[0].fn();
  assert.equal(runs, 1);
  page.hidden = true;
  await timers[0].fn();
  assert.equal(runs, 1, 'not while hidden');
  page.hidden = false;
  await listeners.visibilitychange[0]();
  assert.equal(runs, 2);
});

test('a tick still running holds back the next one', async () => {
  const { hosted, timers } = load();
  let release;
  let runs = 0;
  hosted.poll(() => { runs += 1; return runs === 1 ? new Promise((resolve) => { release = resolve; }) : null; });
  const first = timers[0].fn();
  await timers[0].fn();
  assert.equal(runs, 1);
  release();
  await first;
  await timers[0].fn();
  assert.equal(runs, 2);
});

test('the list counts asks only for a live pane, and names its count apart from "need you"', () => {
  const { hosted } = load();
  const live = { needs: 2, pane: { live: true, status: 'working' } };
  const closed = { needs: 1, pane: { live: false, label: 'echo-old' } };  // the reviewer's closed-pane session E
  const unseen = { needs: 3, pane: null };  // never seen in a Herdr pane
  assert.equal(hosted.asks(live), '2 since your last message');
  assert.equal(hosted.asks({ ...live, needs: 0 }), '');
  assert.equal(hosted.waiting(closed), 0);
  assert.equal(hosted.asks(closed), '');
  assert.equal(hosted.asks(unseen), '');
  assert.equal(hosted.closedPane(closed), true);
  assert.equal(hosted.closedPane(live), false);
  assert.equal(hosted.closedPane(unseen), false, 'no pane seen is not a closed pane');
  assert.doesNotMatch(hosted.asks(live), /need/i);
});

test('a plain page queues a send with the token, as plain JSON, under an id of its own', async () => {
  const { hosted, posts } = load();
  const first = await hosted.enqueue('aaaaaaaa-1111-4111-8111-111111111111', 'A1=accept;A2=inline');
  const second = await hosted.enqueue('aaaaaaaa-1111-4111-8111-111111111111', 'again');
  assert.notEqual(first.id, second.id);
  assert.match(first.id, /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/);
  assert.equal(posts.length, 2);
  assert.equal(posts[0].url, '/api/transcript-reader/queue');
  assert.equal(posts[0].options.headers['x-transcript-reader-token'], TOKEN);
  assert.equal(posts[0].options.headers['Content-Type'], 'application/json');
  assert.deepEqual(posts[0].body, { copy: 'hosted', id: first.id, object: { session_id: 'aaaaaaaa-1111-4111-8111-111111111111', text: 'A1=accept;A2=inline', at: first.at } });
  assert.ok(Math.abs(first.at - Date.now() / 1000) < 5);
});

test('a refused or unreachable queue says why, and a restarted server reloads the page once', async () => {
  const refused = load({ posted: { status: 429, body: { status: 'error', code: 'queue_full', message: 'Too many messages are waiting for the laptop.' } } });
  await assert.rejects(refused.hosted.enqueue('aaaaaaaa-1111-4111-8111-111111111111', 'x'), /Too many messages/);
  const stat = load({ posted: { status: 404, body: undefined } });
  await assert.rejects(stat.hosted.enqueue('aaaaaaaa-1111-4111-8111-111111111111', 'x'), /cannot take a message yet/);
  const restarted = load({ posted: { status: 403, body: { status: 'error', message: 'Missing or invalid token' } } });
  await assert.rejects(restarted.hosted.enqueue('aaaaaaaa-1111-4111-8111-111111111111', 'x'), /Reconnecting/);
  assert.equal(restarted.reloads(), 1);
});

test('a receipt is read from r/, and is none while the laptop has not written it', async () => {
  const id = '11111111-aaaa-4aaa-8aaa-aaaaaaaaaaa1';
  const { hosted, calls } = load({ objects: { [`r/${id}.json`]: { id, state: 'sent', label: 'alpha', at: 5 } } });
  assert.deepEqual(await hosted.receipt(id), { id, state: 'sent', label: 'alpha', at: 5 });
  assert.equal(await hosted.receipt('22222222-aaaa-4aaa-8aaa-aaaaaaaaaaa2'), null);
  assert.equal(calls[0].options.headers['x-transcript-reader-token'], TOKEN);
});

test('new page code reloads the page once per stamp, and an older deployed shell is said so rather than reloaded every minute', () => {
  const { hosted, reloads } = load();
  assert.equal(hosted.outdated(), '');
  hosted.pageChanged('stamp-a');             // the index names newer page code: load the page again
  assert.equal(reloads(), 1);
  assert.equal(hosted.outdated(), '');
  hosted.pageChanged('stamp-a');             // the reloaded page still differs: the host's shell is older
  assert.equal(reloads(), 1, 'no second reload');
  assert.match(hosted.outdated(), /older than the laptop's: deploy the new shell pages/);
  const again = load();
  again.hosted.pageChanged('stamp-a');
  again.hosted.pageChanged('stamp-b');       // a still newer stamp is a new reason to reload
  assert.equal(again.reloads(), 2);
  assert.equal(again.hosted.outdated(), '');
});

test('a leader\'s tasks come with its conversation, and stay while its stamp is the same (the By task grouping reads them)', async () => {
  const leader = { dir: '~/fm/firstmate', tasks: { x: { title: 'Task X', state: 'Done' } } };
  const objects = { ...OBJECTS, 's/a.json': { id: 'a', exchanges: [{ at: 900 }], leader } };
  const { hosted } = load({ objects });
  const first = hosted.data(INDEX, null);
  await hosted.conversation(first.sessions[0]);
  await hosted.conversation(first.sessions[1]);
  assert.deepEqual(JSON.parse(JSON.stringify(first.sessions[0].leader)), leader);
  assert.equal(first.sessions[1].leader, undefined, 'a conversation that is not a leader\'s has none');
  const next = hosted.data({ ...INDEX, as_of: 2000 }, first);
  assert.deepEqual(JSON.parse(JSON.stringify(next.sessions[0].leader)), leader, 'a newer index with the same stamp keeps it with the turns');
  const changed = hosted.data({ ...INDEX, as_of: 2000, conversations: [{ ...INDEX.conversations[0], stamp: 's9' }, INDEX.conversations[1]] }, first);
  assert.equal(changed.sessions[0].leader, undefined, 'a changed conversation is loaded again, with its own');
});

test('the agent comes with a conversation\'s object when the index entry has none (the lite page\'s index does not say), so the box can say Send is not supported for Copilot, and it stays while the stamp is the same', async () => {
  const objects = { ...OBJECTS, 's/a.json': { id: 'a', exchanges: [{ at: 900 }], agent: 'copilot' } };
  const { hosted } = load({ objects });
  const first = hosted.data(INDEX, null);
  assert.equal(first.sessions[0].agent, undefined, 'the index entry names none');
  await hosted.conversation(first.sessions[0]);
  await hosted.conversation(first.sessions[1]);
  assert.equal(first.sessions[0].agent, 'copilot');
  assert.equal(first.sessions[1].agent, undefined, 'a conversation whose object names none has none');
  const next = hosted.data({ ...INDEX, as_of: 2000 }, first);
  assert.equal(next.sessions[0].agent, 'copilot', 'a newer index with the same stamp keeps it with the turns');
  const changed = hosted.data({ ...INDEX, as_of: 2000, conversations: [{ ...INDEX.conversations[0], stamp: 's9' }, INDEX.conversations[1]] }, first);
  assert.equal(changed.sessions[0].agent, undefined, 'a changed conversation is loaded again, with its own');
  const named = hosted.data({ ...INDEX, conversations: [{ ...INDEX.conversations[0], agent: 'codex' }, INDEX.conversations[1]] }, null);
  await hosted.conversation(named.sessions[0]);
  assert.equal(named.sessions[0].agent, 'copilot', 'what the object says wins over the entry');
});

test('a conversation\'s tool output is its own object, asked for once per stamp and never for a conversation that has none', async () => {
  const steps = { object: 't/a.json', stamp: 't1' };
  const index = { ...INDEX, steps_from: 400, conversations: [{ ...INDEX.conversations[0], steps }, INDEX.conversations[1]] };
  const { hosted, calls } = load({ objects: { ...OBJECTS, 't/a.json': { outputs: { 'turn:0': 'all good' } } } });
  const data = hosted.data(index, null);
  assert.equal(data.steps_from, 400, 'the window the build computed, which the page measures a step against');
  assert.deepEqual(data.sessions[0].steps, steps);
  assert.equal(data.sessions[1].steps, undefined);
  assert.deepEqual(JSON.parse(JSON.stringify(await hosted.steps(data.sessions[0]))), { outputs: { 'turn:0': 'all good' } });
  await hosted.steps(data.sessions[0]);
  assert.deepEqual(JSON.parse(JSON.stringify(await hosted.steps(data.sessions[1]))), { outputs: {} });
  assert.deepEqual(calls.map((c) => c.url), ['t/a.json'], 'one ask, for the conversation that has output');
  assert.equal(await hosted.stepsHeld(data.sessions[0]), false, 'a plain copy keeps nothing on the device');
  assert.equal(hosted.data({ ...INDEX }, null).steps_from, 0, 'an index from before the window has none');
});

test('the plain copy\'s Sync asks the laptop to build the plain copy, and waits for it', async () => {
  const { hosted, posts, calls } = load({ objects: { ...OBJECTS, '/api/transcript-reader/copy-sync?copy=hosted': { status: 'ok', copy: 'hosted', state: 'done' } },
    posted: { status: 200, body: { status: 'ok', copy: 'hosted', state: 'running' } } });
  assert.equal(await hosted.prepare(), 'plain');
  const states = [];
  assert.deepEqual(JSON.parse(JSON.stringify(await hosted.build((state) => states.push(state), { pause: async () => {} }))), { built: true });
  assert.deepEqual(posts.map((post) => [post.url, post.body]), [['/api/transcript-reader/copy-sync', { copy: 'hosted' }]]);
  assert.equal(posts[0].options.headers['x-transcript-reader-token'], TOKEN);
  assert.deepEqual(calls.filter((call) => call.url.includes('copy-sync')).map((call) => call.url), ['/api/transcript-reader/copy-sync?copy=hosted']);
  assert.deepEqual(states, ['running']);
});

test('a page with no token (a static host, a file) is not one the laptop can build for', () => {
  assert.equal(load({ objects: OBJECTS }).hosted.served(), true);
  assert.equal(load({ objects: OBJECTS, token: '' }).hosted.served(), false);
});

// ---------------------------------------------------------------- the newest object: a phone's first look at a long conversation (build_prototype, "The newest object")

const LONG = {
  as_of: 2000, since: 500, homes: ['main'], template: 'abc', summaries: [], stars: [],
  conversations: [
    { id: 'l', ids: ['l'], home: 'main', object: 's/l.json', stamp: 'w1', last: 1900, needs: 1, turns: 5, newest: { object: 'n/l.json', stamp: 'n1', from: 3 } },
    { id: 's', ids: ['s'], home: 'main', object: 's/s.json', stamp: 'x1', last: 1800, needs: 0, turns: 1 },
  ],
  documents: {}, weeks: {},
};
const TURN = (n, extra = {}) => ({ source: 'captain', kind: 'message', at: 1000 + n, reply_at: 1001 + n, folded: false, verdict: 'ok', uid: `u${n}`, input: `question ${n}`, reply: `answer ${n}`, steps: [{ k: 'ran' }], tags: [['t1', 'marked']], ...extra });
const LIGHT = turn => { const { uid, input, reply, steps, label, ...light } = turn; return light; };
const WHOLE = { id: 'l', exchanges: [0, 1, 2, 3, 4].map((n) => TURN(n)), leader: { tasks: { t1: { title: 'One' } } }, documents: { d1: { id: 'd1', name: 'a.md' }, d2: { id: 'd2', name: 'b.md' } } };
const NEWEST = { id: 'l', from: 3, total: 5, earlier: [0, 1, 2].map((n) => LIGHT(TURN(n))), exchanges: [TURN(3), TURN(4)], leader: WHOLE.leader, documents: { d2: WHOLE.documents.d2 } };
const LONG_OBJECTS = { 'index.json': LONG, 's/l.json': WHOLE, 'n/l.json': NEWEST, 's/s.json': { id: 's', exchanges: [TURN(0)] } };

test('a conversation with a newest object loads only that when the page asks for its newest turns: the older turns are hollow skeletons, and the real ones start where `partial` says', async () => {
  const { hosted, calls } = load({ objects: LONG_OBJECTS });
  const data = hosted.data(await hosted.index(), null);
  const session = await hosted.conversation(data.sessions[0], { newest: true });
  assert.deepEqual(calls.map((c) => c.url).filter((u) => u !== 'index.json'), ['n/l.json'], 'the whole object is not asked for');
  assert.equal(session.exchanges.length, 5, 'every turn has its number');
  assert.deepEqual(plain(session.partial), { from: 3, total: 5 });
  const [first] = session.exchanges;
  assert.equal(first.hollow, true);
  assert.deepEqual([first.source, first.at, first.reply_at, first.verdict, first.folded, plain(first.tags)], ['captain', 1000, 1001, 'ok', false, [['t1', 'marked']]], 'what counts, orders and tags a turn is kept');
  assert.deepEqual([first.input, first.reply, first.label, plain(first.steps), first.uid], ['', '', '', [], ''], 'its words, steps and id are empty, never missing');
  assert.equal(session.exchanges[3].reply, 'answer 3');
  assert.equal(session.exchanges[3].hollow, undefined, 'the newest turns are the real ones');
  assert.equal(session.leader.tasks.t1.title, 'One');
  assert.deepEqual(Object.keys(session.docMeta), ['d2'], 'the files the newest turns name');
});

test('without the option, or for a conversation that has no newest object, the whole object is loaded', async () => {
  const { hosted, calls } = load({ objects: LONG_OBJECTS });
  const data = hosted.data(await hosted.index(), null);
  await hosted.conversation(data.sessions[0]);
  assert.deepEqual(calls.map((c) => c.url).filter((u) => u !== 'index.json'), ['s/l.json']);
  assert.equal(data.sessions[0].partial, undefined);
  assert.equal(data.sessions[0].exchanges[0].reply, 'answer 0');
  await hosted.conversation(data.sessions[1], { newest: true });
  assert.deepEqual(calls.map((c) => c.url).slice(-1), ['s/s.json'], 'a short conversation has only its own object');
  assert.equal(data.sessions[1].partial, undefined);
});

test('asking for the conversation without the option makes a held-as-newest one whole, and so does `whole`: the newest turns are the same turns, the older ones now have their words', async () => {
  const { hosted, calls } = load({ objects: LONG_OBJECTS });
  const data = hosted.data(await hosted.index(), null);
  const session = await hosted.conversation(data.sessions[0], { newest: true });
  const kept = session.exchanges[4].uid;
  await hosted.conversation(session);
  assert.deepEqual(calls.map((c) => c.url).filter((u) => u !== 'index.json'), ['n/l.json', 's/l.json']);
  assert.equal(session.partial, undefined);
  assert.equal(session.exchanges.length, 5);
  assert.equal(session.exchanges[0].reply, 'answer 0');
  assert.equal(session.exchanges[0].hollow, undefined);
  assert.equal(session.exchanges[4].uid, kept);
  assert.deepEqual(Object.keys(session.docMeta), ['d1', 'd2'], 'every file it lists now');
  assert.equal(await hosted.conversation(session, { newest: true }), session, 'a whole conversation stays whole');
  assert.equal(calls.filter((c) => c.url === 's/l.json').length, 1);
});

test('`whole` loads a conversation not loaded yet and is the same call as asking for the rest', async () => {
  const { hosted, calls } = load({ objects: LONG_OBJECTS });
  const data = hosted.data(await hosted.index(), null);
  await hosted.whole(data.sessions[0]);
  assert.deepEqual(calls.map((c) => c.url).filter((u) => u !== 'index.json'), ['s/l.json']);
  assert.equal(data.sessions[0].exchanges.length, 5);
  assert.equal(data.sessions[0].partial, undefined);
});

test('a conversation let go while its rest is coming is still made whole by it', async () => {
  const { hosted } = load({ objects: LONG_OBJECTS });
  const data = hosted.data(await hosted.index(), null);
  const session = await hosted.conversation(data.sessions[0], { newest: true });
  const coming = hosted.whole(session);
  session.exchanges = null; delete session.partial;  // the page let it go (it was not the one on screen any more)
  await coming;
  assert.equal(session.exchanges.length, 5);
  assert.equal(session.partial, undefined);
});

test('a newer index keeps a conversation held as its newest turns while its stamp is the same, and loads the newest turns again when it changed, or the whole object if the rest was asked for', async () => {
  const { hosted, calls } = load({ objects: LONG_OBJECTS });
  const first = hosted.data(await hosted.index(), null);
  await hosted.conversation(first.sessions[0], { newest: true });
  const same = hosted.data(LONG, first);
  assert.equal(same.sessions[0].exchanges, first.sessions[0].exchanges);
  assert.deepEqual(plain(same.sessions[0].partial), { from: 3, total: 5 });
  const moved = { ...LONG, as_of: 2100, conversations: [{ ...LONG.conversations[0], stamp: 'w2', turns: 6, newest: { object: 'n/l.json', stamp: 'n2', from: 4 } }, LONG.conversations[1]] };
  const objects = { ...LONG_OBJECTS, 'index.json': moved, 'n/l.json': { ...NEWEST, from: 4, total: 6, earlier: [0, 1, 2, 3].map((n) => LIGHT(TURN(n))), exchanges: [TURN(4), TURN(5)] },
    's/l.json': { ...WHOLE, exchanges: [0, 1, 2, 3, 4, 5].map((n) => TURN(n)) } };
  const { hosted: later, calls: laterCalls } = load({ objects });
  const one = later.data(await later.index(), null);
  await later.conversation(one.sessions[0], { newest: true });
  const next = later.data(moved, one);
  assert.equal(next.sessions[0].exchanges, one.sessions[0].exchanges, 'the stamp the page holds is the one the index names');
  const changed = later.data({ ...moved, as_of: 2200, conversations: [{ ...moved.conversations[0], stamp: 'w3', newest: { object: 'n/l.json', stamp: 'n3', from: 4 } }, moved.conversations[1]] }, next);
  assert.equal(changed.sessions[0].exchanges, null, 'a new stamp drops the turns');
  assert.equal(changed.sessions[0].partial, undefined);
  await later.conversation(changed.sessions[0], { newest: true });
  assert.deepEqual(laterCalls.map((c) => c.url).filter((u) => u.startsWith('n/') || u.startsWith('s/l')), ['n/l.json', 'n/l.json'], 'the newest turns again, not the whole object');
  // Once the rest was asked for, a new stamp brings the whole object, not the phone's first look.
  await later.whole(changed.sessions[0]);
  const wholeAgain = later.data({ ...moved, as_of: 2300, conversations: [{ ...moved.conversations[0], stamp: 'w4' }, moved.conversations[1]] }, changed);
  assert.equal(wholeAgain.sessions[0].wholeHeld, true);
  await later.conversation(wholeAgain.sessions[0], { newest: true });
  assert.equal(wholeAgain.sessions[0].partial, undefined);
  assert.equal(laterCalls.filter((c) => c.url === 's/l.json').length, 2);
  assert.ok(calls.length >= 1);
});

test('a newest object the server does not give (an older server, a file taken away) falls back to the whole object, and is asked for again next time', async () => {
  const objects = { ...LONG_OBJECTS };
  delete objects['n/l.json'];
  const { hosted, calls } = load({ objects });
  const data = hosted.data(await hosted.index(), null);
  const session = await hosted.conversation(data.sessions[0], { newest: true });
  assert.deepEqual(calls.map((c) => c.url).filter((u) => u !== 'index.json'), ['n/l.json', 's/l.json']);
  assert.equal(session.partial, undefined);
  assert.equal(session.exchanges[0].reply, 'answer 0', 'the whole conversation');
  // And when the whole object is not there either, the page is told so.
  const none = { ...LONG_OBJECTS };
  delete none['n/l.json']; delete none['s/l.json'];
  const { hosted: bare } = load({ objects: none });
  const fresh = bare.data(await bare.index(), null);
  await assert.rejects(bare.conversation(fresh.sessions[0], { newest: true }), /not built yet/);
  assert.equal(fresh.sessions[0].exchanges, null);
});
