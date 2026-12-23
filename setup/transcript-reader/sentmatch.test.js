'use strict';

// Tests for how the reader page decides that a message it sent has arrived (prototype/undosend.js: sentOpening, sentLanded, describeSend, and template.html's
// deliverDock). Run from the repo root:
//   node --test setup/transcript-reader/sentmatch.test.js
//
//   C  a delivered message clears its faded copy even when Claude Code logged it rewritten (NFC, no invisible characters)
//   A  what the card says once the laptop has read the session's log, and what the page does with a message the agent did not take
//
// undosend.js runs on its own; the page's own takeSentFromComposer and deliverDock are cut out of template.html and run against stand-ins that record what
// they do. Nothing is served, and the fixtures hold only invented words.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const vm = require('vm');
const sendConfirm = require('./sendconfirm');

const read = (name) => fs.readFileSync(path.join(__dirname, 'prototype', name), 'utf8');
const page = read('template.html');
// In this realm (not a sandbox), so the arrays it makes compare equal to the test's own.
const { sentOpening, sentLanded, describeSend } = new Function(read('undosend.js') + '\nreturn { sentOpening, sentLanded, describeSend };')();

// ------------------------------------------------------------------------------------------------------------------------------------ C

// What the owner typed (as it comes from a chat app: letters in pieces) and what Claude Code logged for it. Every difference but the last is inside the first 80 characters,
// and the text is longer than 80.
const LOGGED = 'Tr\u1ea3 l\u1eddi: 1. m\u00e3 m\u1edbi trong d\u1ef1 \u00e1n, 2. ch\u01b0a c\u00f3 thay \u0111\u1ed5i n\u00e0o, 3. s\u1ebd g\u1eedi sau, v\u00e0 t\u00f4i s\u1ebd g\u1eedi th\u00eam chi ti\u1ebft v\u00e0o chi\u1ec1u nay';
const SENT_AT = 1000;
assert.ok(LOGGED.length > 85);
const absorbed = (input, at = SENT_AT + 8) => ({ source: 'captain', at, input });
const pending = (text) => ({ text, at: SENT_AT, label: 'notebook-dev', agent: 'working' });

// The old rule of the page, on the raw text: what failed.
const oldOpening = (text) => text.replace(/\s+/g, ' ').trim().slice(0, 80);

const VARIANTS = {
  'the whole text decomposed (NFD)': LOGGED.normalize('NFD'),
  'one decomposed letter': LOGGED.replace('m\u1edbi', 'mo\u031b\u0301i'),
  'a zero-width space': LOGGED.replace('m\u00e3 m\u1edbi', 'm\u00e3\u200b m\u1edbi'),
  'a soft hyphen': LOGGED.replace('trong', 'tr\u00adong'),
};
const HARMLESS = {
  'a byte order mark': '\ufeff' + LOGGED,
  'a word joiner': LOGGED.replace('thay', 'th\u2060ay'),
  'a no-break space': LOGGED.replace('2. ch', '2.\u00a0ch'),
  'CRLF and a doubled space': LOGGED.replace(', 2.', ',\r\n2.').replace('3. s', '3.  s'),
  'a difference after character 80': LOGGED.replace('chi\u1ec1u nay', 'chi\u1ec1u mai'),
};

for (const [name, typed] of Object.entries(VARIANTS)) {
  test(`C: a message sent with ${name} clears its faded copy against the log's NFC text`, () => {
    assert.notEqual(oldOpening(typed), oldOpening(LOGGED), 'the page\'s old rule on the raw text did not match: this is the stuck card');
    assert.equal(sentLanded(pending(typed), [absorbed(LOGGED)]), true);
  });
}

for (const [name, typed] of Object.entries(HARMLESS)) {
  test(`C: ${name} still lands`, () => {
    assert.equal(sentLanded(pending(typed), [absorbed(LOGGED)]), true);
  });
}

test('C: a different message, an older one, another person\'s and a message that opens with other words do not clear the copy', () => {
  assert.equal(sentLanded(pending(LOGGED), [absorbed('Something else entirely')]), false);
  assert.equal(sentLanded(pending(LOGGED), [absorbed(LOGGED, SENT_AT - 60)]), false, 'sent before this one');
  assert.equal(sentLanded(pending(LOGGED), [{ ...absorbed(LOGGED), source: 'agent' }]), false);
  assert.equal(sentLanded(pending(LOGGED), [absorbed('Ch\u00e0o. ' + LOGGED)]), false);
  assert.equal(sentLanded(pending(LOGGED), []), false);
  assert.equal(sentLanded(pending(LOGGED), [absorbed(undefined)]), false, 'an exchange with no input');
});

test('C: a command lands by its time alone, as it did', () => {
  assert.equal(sentLanded(pending('/compact'), [absorbed('<command-name>/compact</command-name>')]), true);
  assert.equal(sentLanded(pending('/compact'), [absorbed('anything', SENT_AT - 60)]), false);
});

test('C: the page and the server apply the same rewrite, so a message the server finds in the log is one the page clears', () => {
  const samples = [LOGGED, ...Object.values(VARIANTS), ...Object.values(HARMLESS), '  plain   words\n\nover lines  ', '<pasted_content id="1">pasted</pasted_content> and typed', 'x'.repeat(200), '', '\u200b\u200b'];
  for (const sample of samples) assert.equal(sentOpening(sample), sendConfirm.opening(sample), JSON.stringify(sample.slice(0, 30)));
  assert.equal(sentOpening(LOGGED.normalize('NFD')).length <= 80, true);
});

test('C: the page\'s faded copy is cleared by sentLanded, and the old raw rule is gone from the page', () => {
  assert.ok(page.includes('const landed = p => sentLanded(p, session.exchanges);'), 'pendingNodes asks sentLanded');
  assert.ok(!page.includes('opening(e.input'), 'no copy of the raw rule is left in the page');
  assert.ok(!page.includes('.replace(/\\s+/g, " ").trim().slice(0, 80)'), 'nor its one-line form');
});

// ------------------------------------------------------------------------------------------------------------------------------------ A, the card

const NOW = SENT_AT + 5;
const card = (p, at = NOW) => describeSend({ ...p, label: 'notebook-dev', at: SENT_AT, text: 'words' }, { t: () => '13:16', now: () => at });

test('A: a message the log has reads that the agent has it, and is never "not in the log yet", however long the conversation takes to show it', () => {
  const early = card({ delivered: 'delivered', agent: 'idle' });
  assert.equal(early.stage, 'delivered');
  assert.equal(early.say, 'Sent 13:16 · notebook-dev has it · too late to undo here');
  assert.deepEqual(early.actions, []);
  const late = card({ delivered: 'delivered', agent: 'idle' }, SENT_AT + 300);
  assert.equal(late.say, 'Sent 13:16 · notebook-dev has it · too late to undo here');
  assert.doesNotMatch(late.say, /not in the log/);
  assert.deepEqual(late.actions, ['dismiss'], 'and can be put away if the conversation never shows it');
});

test('A: a message the working agent kept reads so, with the way to take it back while that is still possible', () => {
  const early = card({ delivered: 'queued', agent: 'working' });
  assert.equal(early.stage, 'held-by-agent');
  assert.equal(early.say, 'Sent 13:16 · notebook-dev was working and has it · too late to undo here');
  assert.match(early.hint, /Press ↑ in the pane/);
  const late = card({ delivered: 'queued', agent: 'working' }, SENT_AT + 300);
  assert.equal(late.hint, '');
  assert.deepEqual(late.actions, ['dismiss']);
});

test('A: a message that became the answer to a question says so, and stays until it is put away', () => {
  const answered = card({ delivered: 'answered_dialog', agent: 'idle' });
  assert.equal(answered.stage, 'answered');
  assert.equal(answered.say, 'Sent 13:16 · it went in as the answer to a question notebook-dev was asking, not as a new message');
  assert.deepEqual(answered.actions, ['dismiss']);
});

test('A: with no word from the log the card says what it always said', () => {
  assert.equal(card({ agent: 'idle' }).say, 'Sent 13:16 · waiting for notebook-dev · too late to undo here');
  assert.equal(card({ agent: 'idle' }, SENT_AT + 300).say, 'Sent 13:16 · not in the log yet; check the pane · too late to undo here');
});

// ------------------------------------------------------------------------------------------------------------------------------------ A, the page's Send

// A function of template.html by name, cut out whole (its closing brace is the first "\n  }\n" after it).
function pageFunction(name, async = false) {
  const head = (async ? 'async function ' : 'function ') + name + '(';
  const at = page.indexOf(head);
  assert.ok(at >= 0, 'the page has ' + name);
  return page.slice(at, page.indexOf('\n  }\n', at) + 4);
}

// The page's deliverDock with its other parts replaced by stand-ins: the box, the batch, the faded copies and the status line are the ones it fills in.
function deliverWorld(answer) {
  const world = {
    box: 'the words', batch: [], renders: 0,
    link: { sending: false, result: null, uploading: '', flight: null, pending: [], editing: null, target: null, held: null },
  };
  const photos = { list: () => [], drop: () => {} };
  const sandbox = {
    link: world.link, photos, attach: { deliver: async (items, { send }) => send([]) }, document: { querySelector: () => null }, HOSTED: false, Date, setTimeout: () => 0, Number, String, Math,
    live: { send: async () => answer },
    hosted: {},
    renderDock: () => { world.renders += 1; }, redrawPending: () => {},
    withoutSentItems: (items) => items, keepQueued: () => {}, saveBatch: (sid, items) => { world.batch = items; }, batchOf: () => world.batch,
    sessionOf: () => ({ pane: { label: 'notebook-dev' } }), paneName: () => 'notebook-dev', fmtTime: () => '13:16',
    machines: { foreign: () => false },   // a session of this machine: no send id, no other node
    dockSession: () => ({ id: 's1', ids: ['s1'] }), dock: () => ({ get value() { return world.box; }, set value(v) { world.box = v; } }),
    markTarget: () => {}, saveDraft: () => {}, growDock: () => {}, draftOf: () => null, drafts: {}, keep: () => {},
  };
  vm.createContext(sandbox);
  vm.runInContext(pageFunction('takeSentFromComposer'), sandbox);
  vm.runInContext(pageFunction('deliverDock', true), sandbox);
  world.deliver = () => sandbox.deliverDock({ sid: 's1', text: 'the words', sentItems: [], sentBox: 'the words', pointed: false, sentPhotos: [] });
  return world;
}

test('A: a message the agent did not take goes back in the box, and the words name the session and say so', async () => {
  const w = deliverWorld({ label: 'notebook-dev', status: 'idle', delivery: { state: 'not_delivered', screen: ['  ❯'] } });
  await w.deliver();
  assert.equal(w.box, 'the words', 'back in the box');
  assert.equal(w.link.result.ok, false);
  assert.match(w.link.result.text, /^notebook-dev did not take that message\. It is back in your box/);
  assert.deepEqual(w.link.pending, [], 'no faded copy waits for a log line that will not come');
  assert.equal(w.link.sending, false);
  assert.equal(w.link.flight, null);
});

test('A: with something typed in the box meanwhile, the message goes to the batch instead and nothing typed is overwritten', async () => {
  const w = deliverWorld({ label: 'notebook-dev', status: 'idle', delivery: { state: 'not_delivered', screen: [] } });
  const sending = w.deliver();
  w.box = 'typed while it was out';
  await sending;
  assert.equal(w.box, 'typed while it was out');
  assert.deepEqual(w.batch.map((item) => item.typed), ['the words']);
});

for (const state of ['delivered', 'queued', 'answered_dialog']) {
  test(`A: a message the log has (${state}) shows its faded copy as that, and the box stays empty`, async () => {
    const w = deliverWorld({ label: 'notebook-dev', status: state === 'queued' ? 'working' : 'idle', delivery: { state } });
    await w.deliver();
    assert.equal(w.box, '');
    assert.equal(w.link.result.ok, true);
    assert.equal(w.link.pending.length, 1);
    assert.equal(w.link.pending[0].delivered, state);
    assert.equal(w.link.pending[0].agent, state === 'queued' ? 'working' : 'idle');
    assert.equal(/as the answer to its question/.test(w.link.result.text), state === 'answered_dialog');
  });
}

test('A: with no delivery in the answer the page does what it always did', async () => {
  const w = deliverWorld({ label: 'notebook-dev', status: 'idle' });
  await w.deliver();
  assert.equal(w.box, '');
  assert.equal(w.link.result.text, 'Sent to notebook-dev at 13:16.');
  assert.equal('delivered' in w.link.pending[0], false);
});
