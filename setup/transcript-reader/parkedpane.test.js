'use strict';

// Tests for the page's pane lookups for a conversation moved into a background session (prototype/template.html, paneKey). Run from the repo root:
//   node --test setup/transcript-reader/parkedpane.test.js
// The tab of such a conversation is the background session's, which runs in no pane; the build names the session whose pane it keeps (pane_session),
// and the page looks the live pane up, and sends, by that id. A tab without it behaves as it always did.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const SOURCE = fs.readFileSync(path.join(__dirname, 'prototype', 'template.html'), 'utf8');
const definition = SOURCE.match(/const paneKey = s => [^;]+;/);

test('paneKey: the id a conversation answers for in the live panes is pane_session when the build names one, else its own', () => {
  assert.ok(definition, 'the page defines paneKey');
  const paneKey = vm.runInNewContext(definition[0].replace('const paneKey =', 'paneKey =') + '\npaneKey', {});
  assert.equal(paneKey({ id: 'bg', pane_session: 'parked' }), 'parked');
  assert.equal(paneKey({ id: 'plain' }), 'plain');
  assert.equal(paneKey({ id: 'plain', pane_session: undefined }), 'plain');
  assert.equal(paneKey({ id: 'plain', pane_session: null }), 'plain');
});

test("the live pane, the pane's state and the send all go by paneKey", () => {
  assert.ok(SOURCE.includes('Boolean(link.panes[paneKey(s)])'), 'whether a pane runs it');
  assert.ok(SOURCE.includes('link.panes && link.panes[paneKey(s)]'), 'what the pane is doing');
  assert.ok(SOURCE.includes('link.panes ? link.panes[paneKey(session)] : null'), 'the pane Send types into');
  assert.ok(SOURCE.includes('live.setPaneOf(sid => paneKey(sessionOf(sid) || { id: sid }));'), 'the id the server is asked to send to');
  assert.equal(/link\.panes\[(s|session)\.id\]/.test(SOURCE), false, 'no lookup by the tab\'s own id is left');
});

function loadLive() {
  const fetched = [];
  const sandbox = {
    location: { protocol: 'http:', hostname: 'localhost', reload: () => {} },
    document: { hidden: false, querySelector: () => ({ content: 'ab'.repeat(32) }), activeElement: { tagName: 'BODY' }, addEventListener: () => {} },
    sessionStorage: { getItem: () => null, setItem: () => {} },
    fetch: async (url, options) => { fetched.push({ url, body: JSON.parse(options.body) }); return { ok: true, status: 200, json: async () => ({ status: 'ok' }) }; },
    AbortController, URLSearchParams, setTimeout: (fn) => { fn(); return 0; }, Date, JSON, Math, Number, Error, Promise, Intl, RegExp, String, Array, Object, setInterval: () => 0,
  };
  vm.createContext(sandbox);
  const live = vm.runInContext(fs.readFileSync(path.join(__dirname, 'prototype', 'live.js'), 'utf8') + '\nlive;', sandbox);
  return { live, fetched };
}

test('live.send addresses the session the page names for the pane, and the tab\'s own until it names one', async () => {
  const BG = '5c3ed1ca-b819-4feb-8cb3-d448191e9244', PARKED = '9a5430a5-f30f-446d-a7cd-5c8f03183f33';
  const { live, fetched } = loadLive();
  await live.send(BG, 'before the page names anything');
  live.setPaneOf((sid) => (sid === BG ? PARKED : sid));
  await live.send(BG, 'to the background session\'s tab');
  await live.send('aaaaaaaa-1111-4111-8111-111111111111', 'to a tab nobody moved');
  live.setPaneOf(null);
  await live.send(BG, 'after the hook is taken away');
  assert.deepEqual(fetched.map((call) => [call.url, call.body.session_id, call.body.text]), [
    ['/api/transcript-reader/send', BG, 'before the page names anything'],
    ['/api/transcript-reader/send', PARKED, 'to the background session\'s tab'],
    ['/api/transcript-reader/send', 'aaaaaaaa-1111-4111-8111-111111111111', 'to a tab nobody moved'],
    ['/api/transcript-reader/send', BG, 'after the hook is taken away'],
  ]);
});

test('live.send names the session whose pane takes the message, and its own id until the page says otherwise', () => {
  const LIVE = fs.readFileSync(path.join(__dirname, 'prototype', 'live.js'), 'utf8');
  assert.ok(LIVE.includes('session_id: paneOf(sessionId)'));
  assert.ok(LIVE.includes('let paneOf = id => id;'), 'by default the session itself: every other page and a tab no one moved from');
  assert.ok(LIVE.includes('setPaneOf'));
});

test('the draft, the held message and the conversation stay the tab\'s own: only the pane lookup changes', () => {
  assert.ok(SOURCE.includes('const sid = session.id, sentItems = batchOf(sid).slice()'), 'the hold and the batch are keyed by the tab\'s id');
  assert.ok(SOURCE.includes('const elsewhere = Boolean(link.hold && link.hold.sid !== session.id);'));
});
