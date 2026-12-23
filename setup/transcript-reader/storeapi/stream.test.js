'use strict';

// The stream's asks go to each client by the client's own scope (the automated security review of the S2b commits): an ask the phone may not reach is written to the laptop's clients
// only, on a change and in the snapshot a client gets when it connects. They are computed again when the daemon's mark of its derived asks moves (the third check of the branch, MF2),
// and the phone's answer only while a phone is connected. Run from the repo root:
//   node --test setup/transcript-reader/storeapi/stream.test.js
// A fake store and a fake response: nothing real is read.

const test = require('node:test');
const assert = require('node:assert/strict');
const os = require('os');
const path = require('path');
const fs = require('fs');
const { execFileSync } = require('child_process');
const { createHub } = require('./stream');
const { StoreReader } = require('./store');

const LAPTOP = [{ session: 'a', lines: ['for the laptop and the phone'] }, { session: 'held-by-an-older-session', lines: ['the laptop only'] }];
const PHONE = [LAPTOP[0]];

function fakeResponse() {
  const events = [];
  return {
    events, on() {}, writeHead() {},
    write(chunk) {
      const text = String(chunk);
      const name = (text.match(/^event: (.*)$/m) || [])[1];
      const data = (text.match(/^data: (.*)$/m) || [])[1];
      if (name && data) events.push({ name, data: JSON.parse(data) });
      return true;
    },
  };
}

function hub(state) {
  const store = {
    file: path.join(os.tmpdir(), 'no-such-store.sqlite'), counters: () => [], dataVersion: () => state.version, marks: () => ({ last_idx: null }), session: () => null, turns: () => [],
    status: () => ({ heartbeat_at: 1 }), asksMark: () => state.mark,
  };
  state.looked = { laptop: 0, phone: 0 };
  return createHub({
    store, livePanes: () => state.live, scopeOf: (remote) => (remote ? new Set() : null), pollMs: 20,
    asksNow: (remote) => { state.looked[remote ? 'phone' : 'laptop'] += 1; return { asks: remote ? state.phone : state.laptop }; },
  });
}

const settle = () => new Promise((resolve) => setTimeout(resolve, 150));
const seen = (client) => client.events.filter((event) => event.name === 'asks').map((event) => event.data.asks);

test('a client gets the asks of its own scope when it connects, and a change reaches each as its own', async () => {
  const state = { version: 1, mark: '1||', laptop: LAPTOP, phone: PHONE, live: new Map() };
  const h = hub(state);
  const laptop = fakeResponse();
  const phone = fakeResponse();
  h.add({}, laptop, { remote: false, sessions: [] });
  h.add({}, phone, { remote: true, sessions: [] });
  const first = (client) => client.events.filter((event) => event.name === 'asks').pop().data.asks;
  assert.deepEqual(first(laptop), LAPTOP);
  assert.deepEqual(first(phone), PHONE, 'the phone is not sent the ask held by a session it may not reach');
  // The laptop's answer changes; the phone's does not: the phone is told nothing different, the laptop is told the new one.
  state.version = 2;
  state.live = new Map([['a', { herdr: 'demo', pane: 'w1:p1', label: 'a', status: 'idle', source: 'pid_record' }]]);   // a pane opened: the hub looks at the asks
  state.laptop = [...LAPTOP, { session: 'b', lines: ['another laptop-only ask'] }];
  h.poke();
  await settle();
  assert.deepEqual(seen(laptop).pop(), state.laptop);
  for (const asks of seen(phone)) assert.deepEqual(asks, PHONE, 'every asks event the phone gets is the phone\'s own answer');
  h.close();
});

test('a change the daemon derives reaches the clients with no pane or counter moving, each in its own scope', async () => {
  const state = { version: 1, mark: '1|s|s', laptop: LAPTOP, phone: PHONE, live: new Map() };
  const h = hub(state);
  const laptop = fakeResponse();
  const phone = fakeResponse();
  h.add({}, laptop, { remote: false, sessions: [] });
  h.add({}, phone, { remote: true, sessions: [] });
  const before = { laptop: seen(laptop).length, phone: seen(phone).length };
  // The derivation commits: the store changed (the data version moved) and so did the daemon's mark; no session's counters and no pane did. A laptop-only ask came.
  state.version = 2;
  state.mark = '2|s|s';
  state.laptop = [...LAPTOP, { session: 'new', lines: ['held by an older session: the laptop only'] }];
  h.poke();
  await settle();
  assert.deepEqual(seen(laptop).pop(), state.laptop, 'the laptop is told');
  assert.equal(seen(phone).length, before.phone, 'the phone is told nothing: its own answer did not change');
  // An ask the phone may reach: both are told, each its own answer.
  state.version = 3;
  state.mark = '3|s|s';
  state.laptop = [...state.laptop, { session: 'both', lines: ['for both'] }];
  state.phone = [...PHONE, state.laptop[state.laptop.length - 1]];
  h.poke();
  await settle();
  assert.deepEqual(seen(laptop).pop(), state.laptop);
  assert.deepEqual(seen(phone).pop(), state.phone);
  // A store change that moved neither the mark nor a counter or a pane computes nothing.
  const looked = { ...state.looked };
  state.version = 4;
  h.poke();
  await settle();
  assert.deepEqual(state.looked, looked, 'a change of some other table is not a reason to compute the asks');
  h.close();
});

test('a rolled-back or switched daemon (its stamp moved, not its rows) is a change too', async () => {
  const state = { version: 1, mark: '5|s|s', laptop: LAPTOP, phone: PHONE, live: new Map() };
  const h = hub(state);
  const laptop = fakeResponse();
  h.add({}, laptop, { remote: false, sessions: [] });
  state.version = 2;
  state.mark = '5||s';   // asks_stamp removed: the API keeps its old rule, whose answer is another
  state.laptop = [LAPTOP[0]];
  h.poke();
  await settle();
  assert.deepEqual(seen(laptop).pop(), [LAPTOP[0]]);
  h.close();
});

test('the phone\'s answer is computed only while a phone is connected, and a phone that connects later is not sent twice', async () => {
  const state = { version: 1, mark: '1|s|s', laptop: LAPTOP, phone: PHONE, live: new Map() };
  const h = hub(state);
  const laptop = fakeResponse();
  h.add({}, laptop, { remote: false, sessions: [] });
  state.version = 2; state.mark = '2|s|s'; state.laptop = [...LAPTOP, { session: 'x', lines: ['x'] }];
  h.poke();
  await settle();
  assert.equal(state.looked.phone, 0, 'no phone, no phone answer: not at wake, not on a change');
  const laptopEvents = seen(laptop).length;
  const phone = fakeResponse();
  h.add({}, phone, { remote: true, sessions: [] });
  assert.deepEqual(seen(phone).pop(), PHONE, 'a phone that connects is sent its own answer');
  state.version = 3; state.mark = '3|s|s';   // a derivation that changes nothing either of them can see
  h.poke();
  await settle();
  assert.equal(seen(laptop).length, laptopEvents, 'the laptop is not told again');
  assert.equal(seen(phone).length, 1, 'nor the phone');
  phone.events.length = 0;
  state.version = 4; state.mark = '4|s|s'; state.phone = [];
  h.poke();
  await settle();
  assert.deepEqual(seen(phone).pop(), [], 'a change of the phone\'s own answer reaches it');
  assert.equal(seen(laptop).length, laptopEvents, 'and only it');
  h.close();
});

// A context summary's line is the newest turn in the store while the turn that was running goes on writing under it, so what changes starts at that turn.
test('a turn that writes past a context summary is sent to a page that holds the session open', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'conn-stream-'));
  const run = (...args) => JSON.parse(execFileSync('python3', [path.join(__dirname, 'lab_store.py'), args[0], dir, ...args.slice(1)], { encoding: 'utf8', env: { PATH: process.env.PATH, HOME: dir, PYTHONDONTWRITEBYTECODE: '1' } }));
  const { ids, home } = run('make');
  run('append', ids.alpha, 'user', 'big job');
  const log = path.join(home, fs.readdirSync(home, { recursive: true }).find((name) => String(name).endsWith(ids.alpha + '.jsonl')));
  fs.appendFileSync(log, JSON.stringify({ type: 'user', uuid: 'summary-1', timestamp: new Date().toISOString(), isCompactSummary: true, isVisibleInTranscriptOnly: true,
    message: { role: 'user', content: 'This session is being continued from a previous conversation that ran out of context.' } }) + '\n');
  run('scan');
  const store = new StoreReader({ dir: path.join(dir, 'store') });
  const h = createHub({ store, livePanes: () => new Map(), scopeOf: () => null, asksNow: () => ({ asks: [] }), pollMs: 20 });
  try {
    const client = fakeResponse();
    h.add({}, client, { remote: false, sessions: [ids.alpha] });
    run('append', ids.alpha, 'say', 'Finished the big job.');
    h.poke();
    await settle();
    const sent = client.events.filter((event) => event.name === 'turns').flatMap((event) => event.data.turns);
    assert.deepEqual(sent.filter((turn) => turn.input === 'big job').map((turn) => turn.reply), ['Finished the big job.']);
    const line = store.turns(ids.alpha, { limit: 1 })[0];
    assert.equal(line.kind, 'compacted', 'the store keeps the log\'s order: the line is the newest turn');
    assert.equal(store.turnAt(ids.alpha, store.tailFrom(ids.alpha, line.idx)).input, 'big job');
  } finally { h.close(); store.close(); }
});
