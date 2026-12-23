'use strict';

// node --test setup/transcript-reader/peerfollow.test.js
// Follow Herdr across two machines: it follows the Herdr of the machine whose conversation is on screen. First two whole nodes of the real api.js on unix sockets, each with a stand-in Herdr
// (peernode.js; never a real Herdr, pane or session), to see the far focus reach the near page's state; then the page's own functions, cut out of template.html and run with its machines.js,
// given those answers. Nothing is served over TCP, and the fixtures hold only invented words.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const vm = require('vm');
const { fullNode, cuttableLink } = require('./peernode');
const { A, B, C, turn, object, until } = require('./peerkit');
const shape = require('./peershape');

const D = 'dddddddd-4444-4444-8444-444444444444';
const STATE = '/api/transcript-reader/state';
const INDEX = '/setup/transcript-reader/out/live/index.json';

const read = (name) => fs.readFileSync(path.join(__dirname, 'prototype', name), 'utf8');
const page = read('template.html');
function pageFunction(name) {
  const at = page.indexOf(`function ${name}(`);
  assert.ok(at >= 0, 'the page has ' + name);
  return page.slice(at, page.indexOf('\n  }\n', at) + 4);
}
const pageLine = (name) => {
  const at = page.indexOf(`\n  const ${name} = `);
  assert.ok(at >= 0, 'the page has ' + name);
  return page.slice(at, page.indexOf('\n', at + 1));
};

// Two nodes: the Mac's pane runs A, sigma's pane runs B, and each lists one more conversation its Herdr can move to.
async function pair(t) {
  const conversation = (id, machine, order) => ({ id, object: object(id, [turn(`hello from ${machine}`, `reply on ${machine}`)]), order });
  const sigma = await fullNode(t, { id: 'sigma', label: 'sigma-1', tier: 'shared', session: B, own: [conversation(B, 'sigma', 1796637600), conversation(C, 'sigma', 1796637500)], herdrLabel: 'bravo' });
  const relay = await cuttableLink(t, sigma.lane);
  const mac = await fullNode(t, { id: 'mac', label: 'The Mac', session: A, own: [conversation(A, 'mac', 1796637400), conversation(D, 'mac', 1796637300)],
    links: [{ id: 'sigma', label: 'sigma-1', tier: 'shared', kind: 'socket', socket: relay.socket }] });
  await until(() => mac.supervisor.machines()[0].status === 'up', { what: 'sigma to be up' });
  const state = async () => (await mac.request(STATE)).json;
  const farFocus = (session) => until(async () => { const s = await state(); return s.machineFocus.sigma && s.machineFocus.sigma.session_id === session && s; }, { what: `sigma's Herdr on ${session.slice(0, 2)}` });
  return { sigma, mac, relay, state, farFocus };
}

test('the state call gives the page each linked machine\'s focus, moving as that machine\'s Herdr does, and nothing once the machine does not answer', async (t) => {
  const { sigma, mac, relay, farFocus, state } = await pair(t);
  const first = await farFocus(B);
  assert.equal(first.focus.session_id, A, 'this machine\'s own focus is where it was');
  assert.deepEqual(Object.keys(first.machineFocus.sigma).sort(), ['label', 'readable', 'seq', 'session_id']);
  assert.equal(first.machineFocus.sigma.label, 'bravo');

  sigma.herdr.sessionId = C;
  const second = await farFocus(C);
  assert.ok(second.machineFocus.sigma.seq > first.machineFocus.sigma.seq, 'a change counts up');
  assert.equal(second.focus.session_id, A);
  assert.ok(second.stamps.reader >= first.stamps.reader, 'the change reaches the page as a change of the list');

  const app = (await mac.asApp(STATE)).json;
  assert.equal(app.machineFocus, undefined, 'a client that does not know machines is told of this one only');
  assert.equal(app.focus.session_id, A);

  relay.cut();
  await until(async () => Object.keys((await state()).machineFocus).length === 0, { what: 'the focus of a machine that is down to go' });
});

test('what a far node says of its focus is rebuilt at the door', () => {
  const list = (focus) => shape.shapeList({ api: shape.PEER_API, machine: { id: 'sigma', label: 'sigma-1', tier: 'shared' }, rev: 'abcdef0123456789', as_of: 1, sessions: [], focus }).value.focus;
  assert.deepEqual(list({ seq: 3, session_id: B, label: 'x'.repeat(500), readable: true, herdr: 'work', path: '/etc', __proto__x: 1 }), { seq: 3, session_id: B, label: 'x'.repeat(120), readable: true });
  assert.deepEqual(list({ seq: 3, session_id: null, label: 'shell' }), { seq: 3, session_id: null, label: 'shell' });
  for (const bad of [{ seq: -1, session_id: B }, { seq: 1, session_id: '../../etc' }, { session_id: B }, { seq: 1 }, 'bravo', [B], null]) assert.equal(list(bad), undefined, JSON.stringify(bad));
});

// One load of the page over `sessions`: the follow functions of template.html with its machines.js. `show` picks a conversation as a person does; `took` is one poll's state.
function pageLoad({ sessions, machines, keepOpening = true, on = 0 }) {
  const world = { moves: [], note: { textContent: '' } };
  const sandbox = {
    data: { sessions, machines, generated: 1 }, state: { follow: true, view: 'reader', session: on }, look: { open: false }, canLive: true, HOSTED: false, WATCH: false, FOLLOW_KEY: 'follow',
    document: { getElementById: (id) => (id === 'follow-note' ? world.note : {}), activeElement: null },
    dom: { text: (node, value) => { node.textContent = value; }, prop: () => {} },
    localStorage: { setItem: () => {} }, box: {}, typed: '',
    setAddress: () => {}, showLatest: () => {}, whenReady: (draw) => draw(), render: () => {}, renderDock: () => {}, paintMachines: () => {}, syncFailing: () => false, permNote: () => {},
    marksWritable: () => false, turnUi: { marksOn: false }, pins: { refresh: () => {} }, stars: { refresh: () => {} }, sheetFlags: { refresh: () => {} }, hiddenStore: { refresh: () => {} },
    replyQueue: { refresh: async () => {} }, pinsStamp: () => {}, queueFollow: () => {},
    Date, Intl, Math, Number, String, Array, Boolean, Object, JSON, Map, Set, crypto: require('crypto').webcrypto,
  };
  vm.createContext(sandbox);
  vm.runInContext(read('machines.js'), sandbox);
  vm.runInContext(`const dock = () => box; const dockTyped = () => typed;
    ${pageLine('link')}${pageLine('writing')}
    ${['followedMachine', 'followedFocus', 'followedHerdr', 'renderLive', 'toggleFollow', 'applyFocus', 'takeState'].map(pageFunction).join('\n')}
    link.keepOpening = ${keepOpening};
    var run = { applyFocus, renderLive, toggleFollow, takeState, link };`, sandbox);
  const onScreen = () => sandbox.data.sessions[sandbox.state.session].id;
  return Object.assign(world, {
    took(answer) { sandbox.run.takeState(answer); sandbox.run.applyFocus(); sandbox.run.renderLive(); return onScreen(); },
    show(id) { sandbox.state.session = sessions.findIndex((s) => s.id === id); },
    closeSearch() { sandbox.run.applyFocus(); },
    sigma(status, generated = sandbox.data.generated) {
      sandbox.data.generated = generated;
      sandbox.data.machines = sandbox.data.machines.map((m) => (m.id === 'sigma' ? { ...m, status } : m));
    },
    toggle() { sandbox.run.toggleFollow(); },
    onScreen,
    type(text) { sandbox.typed = text; sandbox.document.activeElement = text ? sandbox.box : null; },
  });
}

const SESSIONS = () => [{ id: A, ids: [A] }, { id: D, ids: [D] }, { id: B, ids: [B], machine: 'sigma' }, { id: C, ids: [C], machine: 'sigma' }];
const UP = () => [{ id: 'mac', self: true, status: 'up' }, { id: 'sigma', label: 'sigma-1', status: 'up', caps: ['send', 'focus'] }];
const at = (seq, session_id, label = 'pane') => ({ seq, session_id, label, readable: true });
const answer = (mine, sigma, built = 1) => ({ focus: mine, machineFocus: sigma ? { sigma } : {}, stamps: { reader: built } });

test('with a conversation of another machine on screen, only that machine\'s Herdr moves the page', () => {
  const p = pageLoad({ sessions: SESSIONS(), machines: UP(), on: 2 });
  assert.equal(p.took(answer(at(1, A), at(1, B))), B, 'the address names the conversation: it stays');
  assert.equal(p.took(answer(at(2, D), at(1, B))), B, 'this machine\'s Herdr moving is not followed');
  assert.equal(p.took(answer(at(2, D), at(2, C))), C, 'sigma\'s is');
});

test('with a conversation of this machine on screen, only this machine\'s Herdr moves the page', () => {
  const p = pageLoad({ sessions: SESSIONS(), machines: UP() });
  assert.equal(p.took(answer(at(1, A), at(1, B))), A);
  assert.equal(p.took(answer(at(1, A), at(2, C))), A, 'sigma\'s Herdr moving is not followed');
  assert.equal(p.took(answer(at(2, D), at(2, C))), D);
});

test('a conversation of another machine chosen by hand is not undone by where that machine\'s Herdr already is', () => {
  const p = pageLoad({ sessions: SESSIONS(), machines: UP() });
  p.took(answer(at(1, A), at(1, B)));
  p.show(C);
  assert.equal(p.took(answer(at(1, A), at(1, B))), C, 'not pulled to sigma\'s focused pane');
  assert.equal(p.took(answer(at(1, A), at(2, B))), B, 'its next change is followed');
  p.show(D);
  assert.equal(p.took(answer(at(1, A), at(2, B))), D, 'and back on this machine, D is not undone either');
  assert.equal(p.took(answer(at(2, A), at(2, B))), A);
});

test('turning Follow on goes to where the Herdr of the machine on screen is now', () => {
  const p = pageLoad({ sessions: SESSIONS(), machines: UP(), on: 2 });
  p.toggle();  // off
  p.took(answer(at(1, A), at(1, C)));
  assert.equal(p.onScreen(), B);
  p.toggle();  // on
  assert.equal(p.took(answer(at(1, A), at(1, C))), C);
});

test('a page opened with no conversation named goes where the Herdr of the machine it opened on is', () => {
  const p = pageLoad({ sessions: SESSIONS(), machines: UP(), on: 2, keepOpening: false });
  assert.equal(p.took(answer(at(1, A), at(1, C))), C);
});

test('a far machine cannot move the page to a conversation of this machine', () => {
  const p = pageLoad({ sessions: SESSIONS(), machines: UP(), on: 2 });
  p.took(answer(at(1, A), at(1, B)));
  assert.equal(p.took(answer(at(1, A), at(2, D))), B);
});

test('while a message is being written the page waits, and names the machine whose Herdr moved', () => {
  const p = pageLoad({ sessions: SESSIONS(), machines: UP(), on: 2 });
  p.took(answer(at(1, A), at(1, B)));
  p.type('half a sentence');
  assert.equal(p.took(answer(at(1, A), at(2, C, 'charlie'))), B);
  assert.equal(p.note.textContent, 'Herdr on sigma-1 is on charlie; following once the message box is sent or left.');
  p.type('');
  assert.equal(p.took(answer(at(1, A), at(2, C, 'charlie'))), C);
});

test('a switch still waiting is dropped when another machine\'s focus comes back elsewhere after a gap', () => {
  const waiting = () => {
    const p = pageLoad({ sessions: SESSIONS(), machines: UP(), on: 2 });
    p.took(answer(at(1, A), at(5, B)));
    p.type('half a sentence');
    assert.equal(p.took(answer(at(1, A), at(6, C, 'charlie'))), B);
    return p;
  };
  const gap = (p) => {
    p.sigma('down');
    p.took(answer(at(1, A)));
    p.sigma('up');
  };
  const left = (p, focus) => {
    assert.equal(p.took(answer(at(1, A), focus)), B);
    assert.equal(p.note.textContent, '');
    p.type('');
    assert.equal(p.took(answer(at(1, A), focus)), B);
  };

  const dropped = waiting();
  gap(dropped);
  left(dropped, at(7, B, 'bravo'));

  left(waiting(), at(1, B, 'bravo'));  // a restart the page saw no gap of

  const stillThere = waiting();
  gap(stillThere);
  assert.equal(stillThere.took(answer(at(1, A), at(1, C, 'charlie'))), B);
  stillThere.type('');
  assert.equal(stillThere.took(answer(at(1, A), at(1, C, 'charlie'))), C, 'the same pane: the wait goes on');
});

test('a far node too old to say where its Herdr is gets one line, and a machine that is down gets none', () => {
  const old = UP(); old[1].caps = ['send'];
  const p = pageLoad({ sessions: SESSIONS(), machines: old, on: 2 });
  assert.equal(p.took(answer(at(1, A))), B);
  assert.equal(p.note.textContent, 'sigma-1\'s copy of the node is older than this one, so Follow Herdr cannot follow it: copy it again.');
  const down = UP(); down[1] = { id: 'sigma', label: 'sigma-1', status: 'down' };
  const q = pageLoad({ sessions: SESSIONS(), machines: down, on: 2 });
  assert.equal(q.took(answer(at(1, A))), B);
  assert.equal(q.note.textContent, '');
});

test('a far focus with no name for its pane still waits while a message is being written', () => {
  const p = pageLoad({ sessions: SESSIONS(), machines: UP(), on: 2 });
  p.took(answer(at(1, A), at(1, B)));
  p.type('half a sentence');
  assert.equal(p.took(answer(at(1, A), { seq: 2, session_id: C, readable: true })), B);
  assert.equal(p.note.textContent, 'Herdr on sigma-1 is on another pane; following once the message box is sent or left.');
  assert.equal(p.took(answer(at(1, A), at(3, C, ''))), B);
});

test('a far node that started again does not move the page by itself', () => {
  const p = pageLoad({ sessions: SESSIONS(), machines: UP() });
  p.took(answer(at(1, A), at(7, B)));
  p.show(C);
  p.took(answer(at(1, A), at(7, B)));
  p.sigma('down');
  assert.equal(p.took(answer(at(1, A))), C, 'the machine stops answering');
  p.sigma('up');
  assert.equal(p.took(answer(at(1, A), at(1, B))), C, 'it is back, counting from the start');
  assert.equal(p.took(answer(at(1, A), at(2, B))), B, 'its next change is followed');
  p.show(C);
  p.took(answer(at(1, A), at(9, B)));
  p.show(C);
  assert.equal(p.took(answer(at(1, A), at(1, B))), C, 'a restart the page saw no gap of: the count went back');
});

test('a far machine that answers with no focus yet has nothing seen: its first focus moves the page', () => {
  const chosen = pageLoad({ sessions: SESSIONS(), machines: UP() });
  chosen.took(answer(at(1, A)));
  chosen.show(C);
  assert.equal(chosen.took(answer(at(1, A))), C);
  assert.equal(chosen.took(answer(at(1, A), at(1, B))), B, 'chosen by hand before sigma had a focus');

  const restarted = pageLoad({ sessions: SESSIONS(), machines: UP() });
  restarted.took(answer(at(1, A), at(7, B)));
  restarted.show(C);
  restarted.took(answer(at(1, A), at(7, B)));
  restarted.sigma('down');
  restarted.took(answer(at(1, A)));
  restarted.sigma('up');
  assert.equal(restarted.took(answer(at(1, A))), C);
  assert.equal(restarted.took(answer(at(1, A), at(1, B))), B, 'sigma\'s node started again and had none for a while');

  const opened = pageLoad({ sessions: SESSIONS(), machines: UP(), on: 2 });
  assert.equal(opened.took(answer(at(1, A))), B);
  assert.equal(opened.took(answer(at(1, A), at(1, C))), C, 'opened by address before sigma had a focus');
});

test('no focus for one look, or none asked for yet, does not undo where a far conversation was opened or chosen', () => {
  const p = pageLoad({ sessions: SESSIONS(), machines: UP() });
  p.took(answer(at(1, A), at(3, B)));
  p.show(C);
  p.took(answer(at(1, A), at(3, B)));
  p.took(answer(at(1, A)));
  assert.equal(p.took(answer(at(1, A), at(3, B))), C, 'the same focus again is not a change');

  const early = pageLoad({ sessions: SESSIONS(), machines: UP(), on: 2 });
  early.closeSearch();
  assert.equal(early.took(answer(at(1, A), at(1, C))), B, 'a search closed before the first answer says nothing about sigma');
});

test('a list of machines older or newer than the answer does not say a far machine is up with no focus', () => {
  const chosen = () => {
    const p = pageLoad({ sessions: SESSIONS(), machines: UP() });
    p.took(answer(at(1, A), at(7, B)));
    p.show(C);
    p.took(answer(at(1, A), at(7, B)));
    return p;
  };

  const stillUp = chosen();
  assert.equal(stillUp.took(answer(at(1, A), undefined, 2)), C, 'sigma\'s node is restarting; the list held says it is up');
  assert.equal(stillUp.took(answer(at(1, A), at(1, B), 3)), C, 'it is back where it was, counting from the start');

  const readLater = chosen();
  readLater.sigma('up', 3);
  assert.equal(readLater.took(answer(at(1, A), undefined, 2)), C, 'the answer was given while sigma was away; the list read after it says it is up');
  assert.equal(readLater.took(answer(at(1, A), at(1, B), 3)), C, 'it is back where it was, counting from the start');

  const stillDown = chosen();
  stillDown.sigma('down', 2);
  stillDown.took(answer(at(1, A), undefined, 2));
  assert.equal(stillDown.took(answer(at(1, A), undefined, 3)), C, 'sigma is back with no focus; the list held says it is down');
  stillDown.sigma('up', 3);
  stillDown.took(answer(at(1, A), undefined, 3));
  assert.equal(stillDown.took(answer(at(1, A), at(1, B), 3)), B, 'the list caught up before the first focus');
});

test('this machine with no focus yet has nothing seen after a choice by hand', () => {
  const p = pageLoad({ sessions: SESSIONS(), machines: UP(), on: 2 });
  p.took(answer(null, at(1, B)));
  p.show(A);
  assert.equal(p.took(answer(null, at(1, B))), A);
  assert.equal(p.took(answer(at(1, D), at(1, B))), D, 'this machine\'s first focus is followed');
});

test('a far focus on a session the page does not list from that machine says so', () => {
  const p = pageLoad({ sessions: SESSIONS(), machines: UP(), on: 2 });
  p.took(answer(at(1, A), at(1, B)));
  assert.equal(p.took(answer(at(1, A), at(2, D, 'delta'))), B);
  assert.equal(p.note.textContent, 'Herdr on sigma-1 is on delta, which is not listed from there.');
});

test('a page with no links follows this machine\'s Herdr as before', () => {
  const p = pageLoad({ sessions: [{ id: A, ids: [A] }, { id: D, ids: [D] }], machines: undefined });
  p.took({ focus: at(1, A) });
  assert.equal(p.took({ focus: at(2, D, 'delta') }), D);
  p.show(A);
  assert.equal(p.took({ focus: at(2, D, 'delta') }), A, 'once per focus change');
  assert.equal(p.took({ focus: at(3, null, 'shell') }), A);
  assert.equal(p.note.textContent, 'Herdr is on shell, which runs no agent.');
});

test('the two nodes and the page together: sigma\'s Herdr moves, and a page reading sigma\'s conversation goes with it', async (t) => {
  const { sigma, mac, farFocus } = await pair(t);
  const first = await farFocus(B);
  const index = (await mac.request(INDEX)).json;
  const sessions = index.conversations.map((c) => ({ id: c.id, ids: c.ids, ...(c.machine ? { machine: c.machine } : {}) }));
  const p = pageLoad({ sessions, machines: index.machines, on: sessions.findIndex((s) => s.id === B) });
  assert.equal(p.took(first), B);
  assert.equal(p.note.textContent, '', 'a node of this build says it can be followed');
  sigma.herdr.sessionId = C;
  assert.equal(p.took(await farFocus(C)), C);
});
