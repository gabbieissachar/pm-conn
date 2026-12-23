'use strict';

// The reader page's Send to a session of another machine, run against stand-ins: which send id each try carries. The far node types a message once per id, so a try that
// loses the id can type the same words twice. Run from the repo root:
//   node --test setup/transcript-reader/peerpage.test.js
// sendDock, deliverDock, retryDock, takeSentFromComposer and the batch are cut out of template.html and run with the page's own machines.js, undosend.js, attach.js, docbatch.js and
// draftstore.js. Nothing is served, and the fixtures hold only invented words.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const read = (name) => fs.readFileSync(path.join(__dirname, 'prototype', name), 'utf8');
const page = read('template.html');

function pageFunction(name, async = false) {
  const head = (async ? 'async function ' : 'function ') + name + '(';
  const at = page.indexOf(head);
  assert.ok(at >= 0, 'the page has ' + name);
  return page.slice(at, page.indexOf('\n  }\n', at) + 4);
}

const pageLine = (name) => {
  const at = page.indexOf(`\n  const ${name} = `);
  assert.ok(at >= 0, 'the page has ' + name);
  return page.slice(at, page.indexOf('\n', at + 1));
};

const tabStorage = () => { const held = new Map(); return { getItem: (k) => (held.has(k) ? held.get(k) : null), setItem: (k, v) => { held.set(k, String(v)); }, removeItem: (k) => { held.delete(k); } }; };
// What the page's request throws: the server's words with its status and code, or, when no answer came at all, an error with neither.
const refusal = (status, code, message) => Object.assign(new Error(message), { status, code });
const NOT_CONFIRMED = () => refusal(504, 'peer_unconfirmed', 'Not confirmed: sigma-1 did not answer. It may have been sent.');
const DOWN = () => refusal(503, 'peer_down', 'sigma-1 is not reachable, so nothing was sent. Nothing is queued for a machine that is down.');
const LANDED = { label: 'agent-7', status: 'idle', delivery: { state: 'delivered' } };

// One load of the page, with a session of this machine (near) and one of another (far) in its list. `storage` is the tab's sessionStorage, so a second world over the same one is a reload.
function pageLoad(storage = tabStorage()) {
  const world = { answers: [], sends: [], uploads: 0, uploadedTo: [], storage };
  const sessions = { near: { id: 'near', ids: ['near'] }, far: { id: 'far', ids: ['far'], machine: 'sigma' } };
  const list = [{ id: 'sigma', label: 'sigma-1', status: 'up', caps: ['send', 'upload'] }];
  let shown = 'far';
  const fields = { text: { value: '' }, send: { disabled: false } };
  const boxes = new Map();
  const link = { sending: false, result: null, uploading: '', flight: null, pending: [], editing: null, target: null, held: null, hold: null };
  const sandbox = {
    link, data: { machines: list }, sessionStorage: storage, HOSTED: false, UNDO: 0,
    document: { querySelector: () => null },  // no reader-node tag: a page a Mac served, which uploads a photo as it is
    Date, Intl, Math, Number, String, Array, Boolean, Object, JSON, Map, Set, setTimeout: () => 0, setInterval: () => 0, clearInterval: () => {}, clearTimeout: () => {}, crypto: require('crypto').webcrypto,
    live: {
      upload: async (file, name, machine) => { world.uploads += 1; world.uploadedTo.push(machine); return { id: `up-${world.uploads}` }; },
      send: async (sid, text, images, other) => {
        world.sends.push({ sid, text, images, sendId: other && other.sendId, machine: other && other.machine });
        const answer = world.answers.shift() || LANDED;
        if (answer instanceof Error) throw answer;
        return answer;
      },
    },
    hosted: {},
    dock: (name) => fields[name], dockSession: () => sessions[shown], sessionOf: (id) => sessions[id], paneName: () => 'agent-7', fmtTime: () => '13:16',
    commandAsk: { press: () => 'send' }, newHoldId: () => 'hold', localStorage: tabStorage(),
    renderDock: () => {}, redrawPending: () => {}, keepQueued: () => {}, saveSendHandoff: () => {}, clearSendHandoff: () => {}, endHold: () => { link.hold = null; }, paintHold: () => {},
    markTarget: () => {}, saveDraft: () => {}, growDock: () => {}, draftOf: () => null, keep: () => {},
    holdTimer: 0,
  };
  vm.createContext(sandbox);
  vm.runInContext([read('undosend.js'), read('machines.js'), read('attach.js'), read('docbatch.js'), read('draftstore.js')].join('\n'), sandbox);
  const sendIds = /\n  const keptSends = [^\n]+\n/.exec(page);
  vm.runInContext(`var photos = attach.makeStore();${sendIds ? sendIds[0] : ''}
    var held = null; var sendHold = { begin: (job) => { held = job; return true; }, release: () => { const job = held; held = null; return job(); } };
    var unsent = Object.assign(makeDraftStore({ storage: localStorage, hosted: false }), { dropDraft: () => {}, putDraft: () => {} });
    ${['batchOf', 'saveBatch', 'sameBatchItem', 'withNote', 'batchParts', 'boxPlace', 'dockPointer', 'dockTyped', 'dockPart'].map(pageLine).join('')}
    ${pageFunction('carried')}${pageFunction('withoutSentItems')}${pageFunction('outgoing')}
    ${pageFunction('sendDock')}${pageFunction('takeSentFromComposer')}${pageFunction('deliverDock', true)}${pageFunction('retryDock')}
    var run = { sendDock, retryDock, release: () => sendHold.release(), batch: () => batchOf(dockSession().id).map((item) => item.typed) };`, sandbox);
  const settle = async () => { for (let n = 0; n < 20; n += 1) await new Promise((resolve) => setImmediate(resolve)); };
  Object.assign(world, {
    link,
    show(id) { boxes.set(shown, fields.text.value); shown = id; fields.text.value = boxes.get(id) || ''; },
    type(text) { fields.text.value = text; },
    box: () => fields.text.value,
    batch: () => Array.from(sandbox.run.batch()),
    attach(name, size = 10) { sandbox.photos.add(shown, [{ name, size, type: 'image/png' }]); },
    detach() { for (const item of sandbox.photos.list(shown)) sandbox.photos.remove(shown, item.key); },
    // Send, and the end of its Undo window.
    async send() { sandbox.run.sendDock(); const hold = link.hold; sandbox.run.release(); await settle(); return hold; },
    async retry() { sandbox.run.retryDock(); await settle(); },
  });
  return world;
}

test('a retry that fails because the link is still down keeps the id, and says the first try may have been sent', async () => {
  const w = pageLoad();
  w.type('invented words');
  w.answers.push(NOT_CONFIRMED(), DOWN());
  await w.send();
  await w.retry();
  assert.equal(w.sends.length, 2);
  assert.equal(w.link.result.ok, false);
  assert.match(w.link.result.text, /^Not confirmed: the first try may have been sent\. sigma-1 is not reachable now\.$/);
  assert.ok(w.link.result.retry, 'Retry is still offered');
  await w.send();
  assert.deepEqual(w.sends.map((s) => s.sendId), [w.sends[0].sendId, w.sends[0].sendId, w.sends[0].sendId], 'one message, one id');
  assert.equal(w.link.result.ok, true);
});

test('a message sent from another conversation does not forget the unconfirmed one', async () => {
  const w = pageLoad();
  w.type('invented words');
  w.answers.push(NOT_CONFIRMED());
  await w.send();
  w.show('near');
  w.type('other words');
  await w.send();
  assert.deepEqual(w.sends.map((s) => s.machine), ['sigma', null], 'only a session of another machine names one');
  w.show('far');
  assert.equal(w.box(), 'invented words', 'the unconfirmed words are back in their box');
  await w.send();
  assert.equal(w.sends[2].sendId, w.sends[0].sendId);
});

test('a reload keeps the id of an unconfirmed message', async () => {
  const before = pageLoad();
  before.type('invented words');
  before.answers.push(NOT_CONFIRMED());
  await before.send();
  const after = pageLoad(before.storage);
  after.type('invented words');
  await after.send();
  assert.equal(after.sends[0].sendId, before.sends[0].sendId);
});

test('no answer at all after the request left is not confirmed either', async () => {
  const w = pageLoad();
  w.type('invented words');
  w.answers.push(new TypeError('Failed to fetch'));
  await w.send();
  assert.match(w.link.result.text, /^Not confirmed: /);
  assert.ok(w.link.result.retry);
  await w.retry();
  assert.equal(w.sends[1].sendId, w.sends[0].sendId);
});

test('an answer that settles the message lets the next one be a new message', async () => {
  for (const settled of [refusal(409, 'maybe_sent', 'It is not known whether it reached the pane.'), LANDED]) {
    const w = pageLoad();
    w.type('invented words');
    w.answers.push(NOT_CONFIRMED(), settled);
    await w.send();
    await w.retry();
    assert.equal(w.link.result.retry, undefined);
    w.type('invented words');
    await w.send();
    assert.notEqual(w.sends[2].sendId, w.sends[0].sendId);
  }
});

test('a message that had already landed says when, and that nothing was typed again', async () => {
  const w = pageLoad();
  w.type('invented words');
  w.answers.push(NOT_CONFIRMED(), { label: 'agent-7', already: true, at: 1796637600 });
  await w.send();
  await w.retry();
  assert.match(w.link.result.text, /^Already sent at \d\d:\d\d: the first try reached sigma-1\. Nothing was typed again\.$/);
});

test('a Send, not a Retry, of words the pane already has keeps them in the box, and only the next Send types them again', async () => {
  const w = pageLoad();
  w.type('invented words');
  w.answers.push(NOT_CONFIRMED(), { label: 'agent-7', already: true, at: 1796637600 });
  await w.send();
  await w.send();
  assert.equal(w.sends[1].sendId, w.sends[0].sendId);
  assert.match(w.link.result.text, /^Already sent at \d\d:\d\d: nothing was typed\. Press Send again to send it once more\.$/);
  assert.equal(w.link.result.ok, false, 'it stays on the line: only a success line clears by itself');
  assert.equal(w.link.result.retry, undefined);
  assert.equal(w.box(), 'invented words');
  assert.equal(w.link.pending.length, 0);
  await w.send();
  assert.equal(w.sends.length, 3);
  assert.equal(w.sends[2].text, 'invented words');
  assert.notEqual(w.sends[2].sendId, w.sends[0].sendId);
  assert.equal(w.box(), '');
});

// The next message is typed while the first is still on its way, so the failed first one has no empty box to come back to.
async function failedBehindNewWords(...answers) {
  const w = pageLoad();
  w.type('first words');
  w.answers.push(...answers);
  const going = w.send();
  w.type('next words');
  await going;
  assert.deepEqual(w.batch(), ['first words']);
  return w;
}

test('Retry takes the words the failed try left in the batch, so the next Send does not carry them again', async () => {
  const w = await failedBehindNewWords(NOT_CONFIRMED(), NOT_CONFIRMED(), LANDED);
  await w.retry();
  assert.deepEqual(w.batch(), ['first words'], 'still not known: the words are kept');
  await w.retry();
  assert.deepEqual(w.batch(), []);
  assert.equal(w.box(), 'next words');
  await w.send();
  assert.deepEqual(w.sends.map((s) => s.text), ['first words', 'first words', 'first words', 'next words']);
});

test('a Send of the words a failed try left in the batch takes them once, whether it lands or is already there', async () => {
  for (const answer of [LANDED, { label: 'agent-7', already: true, at: 1796637600 }]) {
    const w = await failedBehindNewWords(NOT_CONFIRMED(), answer);
    w.type('');
    await w.send();
    assert.equal(w.sends[1].text, 'first words');
    assert.equal(w.sends[1].sendId, w.sends[0].sendId);
    assert.deepEqual(w.batch(), answer.already ? ['first words'] : []);
  }
});

test('Retry sends the photos of the first try, not the ones in the box now', async () => {
  const w = pageLoad();
  w.type('look at this');
  w.attach('one.png');
  w.answers.push(NOT_CONFIRMED());
  await w.send();
  w.attach('two.png');
  await w.retry();
  assert.deepEqual(w.uploadedTo, ['sigma'], 'a photo is saved on the machine whose pane gets it');
  assert.equal(w.sends[1].machine, 'sigma');
  assert.deepEqual(Array.from(w.sends[1].images), Array.from(w.sends[0].images));
  assert.equal(w.sends[1].sendId, w.sends[0].sendId);
});

test('the same words with other photos are a new message, and the page says the first may have been sent', async () => {
  const w = pageLoad();
  w.type('look at this');
  w.attach('one.png');
  w.answers.push(NOT_CONFIRMED());
  await w.send();
  w.detach();
  w.attach('two.png', 20);
  const hold = await w.send();
  assert.notEqual(w.sends[1].sendId, w.sends[0].sendId);
  assert.equal(hold.otherPhotos, true);
});

test('the same files picked again are the same message', async () => {
  const w = pageLoad();
  w.type('look at this');
  w.attach('one.png');
  w.answers.push(NOT_CONFIRMED());
  await w.send();
  w.detach();
  w.attach('one.png');
  await w.send();
  assert.equal(w.sends[1].sendId, w.sends[0].sendId);
  assert.deepEqual(Array.from(w.sends[1].images), Array.from(w.sends[0].images), 'under the ids they were saved as');
  assert.equal(w.uploads, 1);
});

test('an id the far node holds for another content says to look at the pane', async () => {
  const w = pageLoad();
  w.type('look at this');
  w.answers.push(NOT_CONFIRMED(), refusal(409, 'send_id_reused', 'That send id was used for another message, so nothing was sent.'));
  await w.send();
  await w.send();
  assert.equal(w.link.result.text, 'Not confirmed: the first try may have been sent. Look at the pane before you send it again.');
  assert.equal(w.link.result.retry, undefined);
});

test('a permission answer with no reply is shown as not confirmed, any other failure as not answered', async () => {
  for (const [error, shown] of [
    [refusal(504, 'peer_unconfirmed', 'Not confirmed: sigma-1 did not answer. The answer may have been taken: look at the pane.'), 'Not confirmed: sigma-1 did not answer. The answer may have been taken: look at the pane.'],
    [refusal(409, 'changed', 'What the agent asks is not what the card showed.'), 'Not answered: What the agent asks is not what the card showed.'],
  ]) {
    const perm = { write: true, errors: new Map(), sending: new Set() };
    let job = null;
    const asked = [];
    const sandbox = { perm, askTimer: 0, ASK_UNDO_SECONDS: 3, askHold: { begin: (run) => { job = run; return true; } }, clearInterval: () => {}, setInterval: () => 0, paintAsks: () => {}, paintAskHold: () => {}, refreshAsks: async () => {},
      live: { permissionAnswer: async (body) => { asked.push(body); throw error; } }, Map, Set };
    vm.createContext(sandbox);
    vm.runInContext(pageFunction('answerAsk'), sandbox);
    sandbox.answerAsk({ id: 'p1', digest: 'd', state: 'open', machine: 'sigma' }, 'allow');
    await job();
    assert.equal(perm.errors.get('p1'), shown);
    assert.deepEqual(JSON.parse(JSON.stringify(asked)), [{ id: 'p1', shown: 'd', decision: 'allow', machine: 'sigma' }], 'answered on the machine that asked');
  }
});
