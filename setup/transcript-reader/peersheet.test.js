'use strict';

// node --test setup/transcript-reader/peersheet.test.js
// The answer sheet and the typed-ask card of a session of another machine (README "Send and files across machines"): the far node's build makes them, its peer lane serves them, the near
// node rebuilds them from an allowlist (peershape.js) and this machine's own sheet page draws them and sends to that machine's pane. Whole nodes of the real api.js on unix sockets with
// stand-ins for Herdr (peernode.js), the real builder over a made-up log in a lab (setup/node/lab.js), and the sheet page's own functions in a vm. No TCP listener, no browser, no
// secret-looking file, invented words only.

const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('crypto');
const fs = require('fs');
const http = require('http');
const path = require('path');
const vm = require('vm');
const shape = require('./peershape');
const peers = require('./peers');
const { fullNode, cuttableLink } = require('./peernode');
const { A, C, tmp, turn, object, sha, stubNode, until } = require('./peerkit');
const { makeLab } = require('../node/lab');

const LIVE = '/setup/transcript-reader/out/live/';
const SEND = '/api/transcript-reader/send';
const OTHER = 'dddddddd-4444-4444-8444-444444444444';   // a session no node of these tests lists: what a hostile node would name
let counter = 0;
const sendId = () => `sheet-send-${String(++counter).padStart(16, '0')}`;

// ------------------------------------------------------------------------------------------------- what the real builder writes comes through the door whole

const ID = 'bbbbbbbb-2222-4222-8222-222222222222';
const ASK = 'ask-20261207T090000Z-aaaa';
const PROSE = `Two calls before I start.

## Review group A - the shape

| ID | Decision | Depends on | Recommended | Answer |
| --- | --- | --- | --- | --- |
| **P1** | What it mutes | - | \`b\` | \`a\` the app only / \`b\` the app and the system |
| **P2** | What happens to held notes | P1 | \`a\` | \`a\` shown after / \`b\` dropped |

Reply with keyed answers: \`P1=...; P2=...\``;

// A typed ask record and its events, as Firstmate's fm-captain-ask.sh writes them, in a home of the lab.
function typedRecord(home) {
  const body = { schema: 'fm-ask.v1', id: ASK, created_at: '2026-12-07T09:00:00Z', home: { path: home, label: 'leader-lab', role: 'leader' },
    writer: { session_id: ID, harness: 'claude', role: 'leader', captain_driven: false, task_id: 't-1' }, title: 'Lab ask', kind: 'decision',
    cards: [{ key: 'Z1', question: 'Which way?', options: [{ value: 'left', note: 'the short one', recommended: true }, { value: 'right', note: '', recommended: false }], recommended: 'left', gate: { task: 'lab-task', mode: 'done', identity: '2026-12-07T08:00:00Z#0' } },
      { key: 'Z2', question: 'How many?', options: [], recommended: null, gate: null }], revises: [], expires_at: null };
  const data = Buffer.from(JSON.stringify(body) + '\n');
  const digest = crypto.createHash('sha256').update(data).digest('hex').slice(0, 12);
  const folder = path.join(home, 'state', 'ask-records');
  fs.mkdirSync(folder, { recursive: true });
  fs.mkdirSync(path.join(home, 'data'), { recursive: true });
  // the gated card's task, held for the captain, so the card is still to answer
  fs.writeFileSync(path.join(home, '.tasks.toml'), 'backend = "markdown"\n\n[markdown]\npath = "data/backlog.md"\n');
  fs.writeFileSync(path.join(home, 'data', 'backlog.md'), ['## In flight', '', '## Queued', `- [ ] lab-task - A lab task (repo: lab) (kind: captain) (hold: fm-hold-v1:${Buffer.from('which way').toString('base64').replace(/=+$/, '')}) (hold-kind: captain)`,
    '  Captain hold set: 2026-12-07T08:00:00Z', '', '  Created: 2026-12-07T07:00:00Z', '## Done', ''].join('\n'));
  fs.writeFileSync(path.join(folder, ASK + '.json'), data);
  fs.writeFileSync(path.join(folder, ASK + '.events'), JSON.stringify({ at: body.created_at, event: 'opened', sha: digest }) + '\n');
  return `ASK_RECORD v1 ${ASK} cards=Z1,Z2 gates=1 sha=${digest} home=leader-lab`;
}

function logOf(line) {
  let n = 0;
  const base = (extra) => ({ sessionId: ID, cwd: '/lab/alpha', uuid: `u${String(n += 1).padStart(8, '0')}x`, timestamp: new Date(Date.UTC(2026, 11, 7, 10, 0, n * 7)).toISOString(), ...extra });
  const user = (content) => base({ type: 'user', message: { role: 'user', content } });
  const say = (content) => base({ type: 'assistant', message: { role: 'assistant', content } });
  return [
    user('plan the quiet mode'), say([{ type: 'text', text: PROSE }]),
    user('now record the ask'), say([{ type: 'tool_use', id: 'toolu_ask', name: 'Bash', input: { command: 'fm-captain-ask.sh' } }]),
    user([{ type: 'tool_result', tool_use_id: 'toolu_ask', content: line }]),
    say([{ type: 'text', text: `Two more calls.\n\n**Z1.** Which way?\n**Z2.** How many?\n\nask: ${ASK}` }]),
  ];
}

test('the real builder\'s answer sheet and card fields cross the allowlist whole: the prose sheet and the typed one', async (t) => {
  const lab = await makeLab({ tier: 'shared', id: 'sigma', label: 'sigma-1' });
  t.after(() => lab.stop());
  const askHome = path.join(lab.base, 'ask-home');
  const line = typedRecord(askHome);
  Object.assign(lab.env, { CONN_READER_TYPED_ASKS: '1', CONN_READER_TYPED_HOMES: askHome });
  fs.writeFileSync(path.join(lab.home, '.claude', 'projects', '-lab-alpha', ID + '.jsonl'), logOf(line).map((r) => JSON.stringify(r)).join('\n') + '\n');
  const outDir = path.join(lab.root, 'setup', 'transcript-reader', 'out');
  fs.mkdirSync(outDir, { recursive: true, mode: 0o700 });
  fs.writeFileSync(path.join(outDir, 'sessions.txt'), ID + '\n');
  const built = lab.run('setup/node/node.sh', 'build');
  assert.equal(built.status, 0, built.stdout + built.stderr);
  const read = (...at) => JSON.parse(fs.readFileSync(path.join(outDir, 'live', ...at), 'utf8'));

  const sheet = read('a', ID + '.json');
  assert.equal(sheet.questionnaires.length, 2, 'a prose questionnaire and a typed one');
  assert.ok(sheet.questionnaires.some((q) => q.typed && q.cards.some((c) => c.typed.gate && c.typed.gate.state === 'open')), 'the typed record is among them, with its gate');
  assert.ok(sheet.questionnaires.some((q) => !q.typed && q.groups), 'and the prose one, with its group');
  const shaped = shape.shapeSheet(sheet);
  assert.equal(shaped.dropped, 0, shaped.detail && JSON.stringify(shaped.detail));
  // less the two things the near node does not take from the far one (`session`) or never reads (a record's `origin`)
  const less = ({ session, typed, ...q }) => ({ ...q, ...(typed ? { typed: (({ origin, ...rest }) => rest)(typed) } : {}) });
  assert.deepEqual(shaped.value.questionnaires, sheet.questionnaires.map(less), 'every field the sheet page reads is there, value for value');

  const index = read('index.json');
  // the stamp the list names is the one the lane answers with (sha1 of the bytes), so an opened sheet is read from the near node's cache until it changes
  assert.equal(index.sheets[ID].stamp, sha(fs.readFileSync(path.join(outDir, 'live', 'a', ID + '.json'))));
  const entry = shape.shapeList({ api: 1, machine: { id: 'sigma', label: 'sigma-1', tier: 'shared' }, as_of: 1, rev: 'a'.repeat(16), kept: { stars: [], pins: [], hidden: [] },
    sessions: [{ id: ID, stamp: 'a'.repeat(16), sheet: { stamp: index.sheets[ID].stamp, list: index.sheets[ID].list } }] });
  assert.deepEqual(entry.value.sessions[0].sheet, { stamp: index.sheets[ID].stamp, list: index.sheets[ID].list });

  const conversation = read('s', ID + '.json');
  const turns = shape.shapeConversation(conversation, { id: ID });
  assert.equal(turns.dropped, 0);
  const cards = (e) => [e.sheet, e.sheet_cards, e.sheet_count];
  assert.deepEqual(turns.value.exchanges.map(cards), conversation.exchanges.map(cards), 'a turn\'s sheet link and the cards its box lists');
  assert.ok(conversation.exchanges.some((e) => e.sheet && e.sheet_cards));
  const typed = conversation.exchanges.find((e) => e.typed).typed;
  const passed = turns.value.exchanges.find((e) => e.typed).typed;
  assert.deepEqual(passed, { id: typed.id, sha: typed.sha, state: typed.state, home: typed.home, writer: { session: typed.writer.session }, open: typed.open, chat: typed.chat },
    'what the reply card draws of the typed ask');
});

// ------------------------------------------------------------------------------------------------- what a far node may not say

test('a far node\'s sheet cannot say where an answer goes, carries no prototype keys or wrong types, and always holds what the page calls methods on', () => {
  const raw = JSON.parse(`{"__proto__":{"polluted":1},"questionnaires":[
    {"session":"${OTHER}","pane":{"label":"x","live":true},"machine":"mac","object":"a/x.json","reply":"r","at":5,"log":"/x\\nrm -rf /","from_session":"not an id","sent":{"__proto__":"x","constructor":"y","Z1":"yes","Z 2":"no","Z3":7},
     "cards":[{"key":"Z1","question":"q","options":[{"value":"a\\nrm","note":"n","recommended":true},{"value":7},"x"],"evil":1},{"key":"__proto__","question":"q"},{"key":"a b","question":"q"},{"question":"no key"},"junk"],
     "resolved":"all","locked":{"key":"Z1"},"typed":{"id":"i","state":"open","open":"Z1","closed":[{"key":"Z1"}],"origin":{"url":"u"}}},
    {"cards":[]}]}`);
  const { value, dropped } = shape.shapeSheet(raw);
  assert.ok(dropped > 0);
  assert.equal(value.questionnaires.length, 1, 'one with no reply is not a questionnaire');
  const [q] = value.questionnaires;
  for (const gone of ['session', 'pane', 'machine', 'object', 'from_session']) assert.equal(q[gone], undefined, gone);
  assert.ok(!q.log.includes('\n'), 'what goes into the line Send types holds no line break');
  assert.deepEqual(q.sent, { Z1: 'yes' });
  assert.deepEqual(q.cards, [{ key: 'Z1', question: 'q', options: [{ value: 'a rm', note: 'n', recommended: true }], depends: '', recommended: '' }]);
  assert.deepEqual([q.resolved, q.locked, q.corrections, q.left_out, q.typed.open, q.typed.answered, q.typed.lag, q.typed.closed, q.typed.sha], [[], [], [], [], [], [], [], [], '']);
  assert.equal({}.polluted, undefined);
  const hostileTurn = shape.shapeConversation({ id: A, exchanges: [{ input: 'i', reply: 'r', sheet: '../x:1', sheet_cards: [{ key: 'constructor', q: 'x' }], typed: { id: 'i' }, settled_by: 'me' }] }, { id: A }).value.exchanges[0];
  assert.deepEqual([hostileTurn.sheet, hostileTurn.sheet_cards, hostileTurn.typed, hostileTurn.settled_by], [undefined, [], undefined, undefined]);
});

test('a far card\'s review group is one the sheet has: the page draws its heading from it', () => {
  const card = (key, group) => ({ key, question: 'q', options: [], group });
  const { value } = shape.shapeSheet({ questionnaires: [{ reply: 'r', groups: [{ label: 'A' }], cards: [card('P1', 0), card('P2', 3), card('P3', 1)] }, { reply: 'r', cards: [card('Z1', 0)] }] });
  assert.deepEqual(value.questionnaires[0].cards.map((c) => c.group), [0, undefined, undefined]);
  assert.equal(value.questionnaires[1].cards[0].group, undefined);
});

test('the list: sheet lines are cut to a bound, so they cannot push the list past the size the near node takes', () => {
  const lines = Array.from({ length: 500 }, (_, i) => ({ at: i, open: 1, title: 't'.repeat(5000) }));
  const { value } = shape.shapeList({ api: 1, machine: { id: 'sigma', label: 's', tier: 'shared' }, as_of: 1, rev: 'a'.repeat(16), sessions: [{ id: A, stamp: 'a'.repeat(16), sheet: { stamp: 'b'.repeat(16), list: lines } }] });
  assert.equal(value.sessions[0].sheet.list.length, 50);
  assert.equal(value.sessions[0].sheet.list[0].title.length, 200);
});

// ------------------------------------------------------------------------------------------------- two nodes

// A sheet as a far node's build wrote it, the session field naming `session` (a hostile or a confused node's own word).
const sheetObject = (session, log) => ({ questionnaires: [{ title: 'Two calls', intro: 'Before I start.', session, at: 1796637605, reply: 'Two calls before I start.', reply_line: 'Reply with keyed answers: P1=...',
  cards: [{ key: 'P1', question: 'Which way?', depends: '', recommended: 'left', options: [{ value: 'left', note: '', recommended: true }] }],
  resolved: [], locked: [], corrections: [], left_out: [], sent: {}, sent_at: null, ...(log ? { log } : {}) }] });

// Gives a node's lite page an answer sheet for conversation `id`, as write_live does.
function giveSheet(node, id, sheet, lines = [{ at: 1796637605, open: 1, title: 'Two calls' }]) {
  const live = path.join(node.outDir, 'live');
  fs.mkdirSync(path.join(live, 'a'), { recursive: true });
  const bytes = Buffer.from(JSON.stringify(sheet));
  fs.writeFileSync(path.join(live, 'a', id + '.json'), bytes);
  const index = JSON.parse(fs.readFileSync(path.join(live, 'index.json'), 'utf8'));
  index.sheets = { ...index.sheets, [id]: { object: `a/${id}.json`, stamp: sha(bytes), list: lines } };
  index.as_of += 1;
  fs.writeFileSync(path.join(live, 'index.json'), JSON.stringify(index));
}

// sigma (shared) with session A, whose one turn asks keyed answers and whose sheet names another session, and the Mac (private) with its own session C, linked through a relay that can be cut.
async function pair(t) {
  const asked = { ...turn('plan it', 'Two calls before I start.'), sheet: `${OTHER.slice(0, 8)}:1796637605`, sheet_cards: [{ key: 'P1', q: 'Which way?', rec: 'left' }], sheet_count: 1,
    documents: [], typed: { id: ASK, state: 'open', sha: 'abc', home: 'lab', writer: { session: 'aaaaaaaa' }, open: ['P1'], chat: [] } };
  const sigma = await fullNode(t, { id: 'sigma', label: 'sigma-1', tier: 'shared', session: A, own: [{ id: A, object: object(A, [asked]), order: 1796637600 }] });
  giveSheet(sigma, A, sheetObject(C));
  const relay = await cuttableLink(t, sigma.lane);
  const mac = await fullNode(t, { id: 'mac', label: 'The Mac', tier: 'private', session: C, own: [{ id: C, object: object(C, [turn('hello', 'hi')]), order: 1796637500 }],
    links: [{ id: 'sigma', label: 'sigma-1', tier: 'shared', kind: 'socket', socket: relay.socket }] });
  await until(() => mac.supervisor.machines()[0].status === 'up', { what: 'sigma to be up' });
  const index = async () => (await mac.request(LIVE + 'index.json')).json;
  await until(async () => (await index()).sheets[A], { what: 'the far sheet in the list' });
  return { sigma, mac, relay, index };
}

test('the Mac\'s page is given the far sheet and its turn, both naming only that conversation, and the sheet\'s Send types once into the sigma pane and into no pane of the Mac', async (t) => {
  const { sigma, mac, index } = await pair(t);
  const found = (await index()).sheets[A];
  assert.equal(found.object, `m/sigma/a/${A}.json`);
  assert.equal(found.list.length, 1);
  const sheet = await mac.request(LIVE + found.object);
  assert.equal(sheet.status, 200, sheet.raw);
  assert.equal(sheet.json.questionnaires[0].session, A, 'not the session the far node named (a pane of the Mac)');
  const conversation = (await mac.request(LIVE + `m/sigma/s/${A}.json`)).json;
  assert.equal(conversation.exchanges[0].sheet, 'aaaaaaaa:1796637605', 'the turn\'s link names its own conversation');
  assert.equal(conversation.exchanges[0].typed.id, ASK);
  // what the sheet page posts for it (the test below runs the page's own script)
  const sent = await mac.post(SEND, { session_id: A, text: 'P1=left', machine: 'sigma', send_id: sendId() });
  assert.equal(sent.status, 200, sent.raw);
  assert.deepEqual(sigma.herdr.prompts, ['P1=left']);
  assert.deepEqual(mac.herdr.prompts, []);
});

test('a client that reads no machine (the native app) is offered no far sheet and no card of one, and this node\'s own sheets stay', async (t) => {
  const { mac } = await pair(t);
  giveSheet(mac, C, sheetObject(C));
  const list = (await mac.asApp(LIVE + 'index.json')).json;
  assert.ok(list.conversations.some((c) => c.machine === 'sigma'), 'it still lists the far conversation');
  assert.deepEqual(Object.keys(list.sheets), [C]);
  assert.notEqual((await mac.asApp(LIVE + `m/sigma/a/${A}.json`)).status, 200);
  const conversation = (await mac.asApp(LIVE + `m/sigma/s/${A}.json`)).json;
  for (const key of ['sheet', 'sheet_cards', 'sheet_count', 'typed', 'documents']) assert.equal(conversation.exchanges[0][key], undefined, key);
  assert.equal(conversation.exchanges[0].reply, 'Two calls before I start.');
});

test('a far node never offers a sheet for a conversation the Mac lists itself', async (t) => {
  const { mac } = await pair(t);
  const merged = mac.supervisor.merge({ version: 1, as_of: 1, conversations: [{ id: A, ids: [A] }], sheets: {}, stars: [] }, { sheets: true });
  assert.deepEqual(merged.sheets, {});
});

test('a sheet the list does not name is not served, and the far node serves one only for a conversation it lists', async (t) => {
  const { sigma, mac } = await pair(t);
  assert.equal((await mac.request(LIVE + `m/sigma/a/${OTHER}.json`)).status, 404);
  fs.writeFileSync(path.join(sigma.outDir, 'live', 'a', OTHER + '.json'), '{"questionnaires":[]}');
  const lane = (target) => new Promise((resolve, reject) => { http.request({ socketPath: sigma.lane, path: target, agent: false }, (res) => { res.resume(); resolve(res.statusCode); }).on('error', reject).end(); });
  for (const id of [OTHER, '..%2F..%2Fsessions.txt']) assert.notEqual(await lane(`/peer/v1/sessions/${id}/sheet`), 200, id);
});

test('with the machine down the sheet already opened is still shown, and Send is refused with nothing queued', async (t) => {
  const { sigma, mac, relay, index } = await pair(t);
  const found = (await index()).sheets[A];
  assert.equal((await mac.request(LIVE + found.object)).status, 200);
  relay.cut();
  await until(() => mac.supervisor.machines()[0].status === 'down', { ms: 10000, what: 'the link to drop' });
  const kept = await mac.request(LIVE + found.object);
  assert.equal(kept.status, 200, kept.raw);
  assert.equal(kept.json.questionnaires[0].session, A);
  const no = await mac.post(SEND, { session_id: A, text: 'P1=left', machine: 'sigma', send_id: sendId() });
  assert.equal(no.status, 503);
  assert.deepEqual(sigma.herdr.prompts, []);
});

test('a conversation cached before the card fields were passed on is asked for again, and still shown from that copy while its machine is down', async (t) => {
  const asked = { ...turn('plan it', 'Two calls.'), sheet: 'aaaaaaaa:1', sheet_cards: [{ key: 'P1', q: 'Which way?' }], sheet_count: 1 };
  const sigma = await fullNode(t, { id: 'sigma', label: 'sigma-1', tier: 'shared', session: A, own: [{ id: A, object: object(A, [asked]), order: 1796637600 }] });
  const relay = await cuttableLink(t, sigma.lane);
  const outDir = tmp('near-');
  const supervisor = peers.create({ machine: { id: 'mac', label: 'The Mac', tier: 'private' }, links: [{ id: 'sigma', label: 'sigma-1', tier: 'shared', kind: 'socket', socket: relay.socket }], outDir, linkDir: tmp('lnk-'), backoff: () => 40, silenceMs: 20000 });
  t.after(() => supervisor.stop());
  supervisor.start();
  await until(() => supervisor.machines()[0].status === 'up', { what: 'sigma to be up' });
  // what the node of before this change kept: the turn with no card fields, under the stamp the far node still names
  const stamp = sha(fs.readFileSync(path.join(sigma.outDir, 'live', 's', A + '.json')));
  const folder = path.join(outDir, 'peers', 'sigma', 's');
  fs.mkdirSync(folder, { recursive: true });
  fs.writeFileSync(path.join(folder, `${A}.${stamp}.json`), JSON.stringify(object(A, [turn('plan it', 'Two calls.')])));
  const found = await supervisor.object('sigma', A);
  assert.equal(JSON.parse(found.bytes).exchanges[0].sheet, 'aaaaaaaa:1');
  const kept = fs.readdirSync(folder).find((name) => new RegExp(`^${A}\\.${stamp}\\.v[0-9a-f]{8}\\.json$`).test(name));
  assert.ok(kept, 'kept under this shape\'s name');
  // and while the machine is down, a copy of the old shape is what there is to show
  relay.cut();
  await until(() => supervisor.machines()[0].status === 'down', { ms: 10000, what: 'the link to drop' });
  fs.unlinkSync(path.join(folder, kept));
  const old = await supervisor.object('sigma', A);
  assert.equal(old.cached, true);
  assert.equal(JSON.parse(old.bytes).exchanges[0].reply, 'Two calls.');
});

test('the cache cap is one for a machine: conversations and sheets together', async (t) => {
  const sigma = await fullNode(t, { id: 'sigma', label: 'sigma-1', tier: 'shared', session: A, own: [{ id: A, object: object(A, [turn('plan it', 'x'.repeat(4000))]), order: 1796637600 }] });
  giveSheet(sigma, A, { questionnaires: [{ ...sheetObject(A).questionnaires[0], reply: 'y'.repeat(4000) }] });
  const relay = await cuttableLink(t, sigma.lane);
  const outDir = tmp('near-');
  // each is a bit over 4000 bytes: room for the conversation or the sheet, not for both
  const supervisor = peers.create({ machine: { id: 'mac', label: 'The Mac', tier: 'private' }, links: [{ id: 'sigma', label: 'sigma-1', tier: 'shared', kind: 'socket', socket: relay.socket }], outDir, linkDir: tmp('lnk-'), backoff: () => 40, silenceMs: 20000, cacheBytes: 7000 });
  t.after(() => supervisor.stop());
  supervisor.start();
  await until(() => (supervisor.entry('sigma', A) || {}).sheet, { what: 'the far sheet listed' });
  await supervisor.object('sigma', A);
  const count = (kind) => fs.readdirSync(path.join(outDir, 'peers', 'sigma', kind)).length;
  assert.equal(count('s'), 1);
  await new Promise((resolve) => setTimeout(resolve, 20));   // the older file is told apart by its time
  await supervisor.object('sigma', A, 'a');
  assert.deepEqual([count('a'), count('s')], [1, 0], 'the older one, the conversation, made room');
});

test('a far node older than this change lists no sheet, and the page is offered none', async (t) => {
  const answers = { '/peer/v1/hello': { status: 'ok', api: 1, machine: { id: 'sigma', label: 'sigma-1', tier: 'shared' }, commit: 'a'.repeat(40), started: 1, now: Date.now() / 1000, token: '1'.repeat(64), caps: ['send'] },
    '/peer/v1/sessions': { api: 1, machine: { id: 'sigma', label: 'sigma-1', tier: 'shared' }, as_of: 1796637700, rev: 'a'.repeat(16), sessions: [{ id: A, stamp: 'b'.repeat(16), pane: { label: 'alpha', live: true } }] } };
  const stub = await stubNode((req, res) => {
    const found = answers[req.url];
    if (found) { res.writeHead(200, { 'content-type': 'application/json' }); res.end(JSON.stringify(found)); return; }
    if (req.url === '/peer/v1/stream') { res.writeHead(200, { 'content-type': 'text/event-stream' }); res.write(`event: hello\ndata: ${JSON.stringify({ api: 1, rev: 'a'.repeat(16) })}\n\n`); return; }
    res.writeHead(404); res.end('{}');
  });
  t.after(() => stub.stop());
  const supervisor = peers.create({ machine: { id: 'mac', label: 'The Mac', tier: 'private' }, links: [{ id: 'sigma', label: 'sigma-1', tier: 'shared', kind: 'socket', socket: stub.socket }], outDir: tmp('near-'), linkDir: tmp('lnk-'), backoff: () => 40, silenceMs: 20000 });
  t.after(() => supervisor.stop());
  supervisor.start();
  await until(() => supervisor.merge({ conversations: [], stars: [] }, { sheets: true }).conversations.length === 1, { what: 'the far list' });
  const merged = supervisor.merge({ conversations: [], stars: [], sheets: {} }, { sheets: true });
  assert.deepEqual(merged.sheets, {});
  await assert.rejects(supervisor.object('sigma', A, 'a'), (e) => e.code === 'gone');
});

// ------------------------------------------------------------------------------------------------- the sheet page's own script

const PAGE_FILE = fs.readFileSync(path.join(__dirname, 'prototype', 'questionnaire.html'), 'utf8');
const MACHINES_JS = fs.readFileSync(path.join(__dirname, 'prototype', 'machines.js'), 'utf8');
const part = (from, to) => {
  const start = PAGE_FILE.indexOf(from), end = PAGE_FILE.indexOf(to, start);
  assert.ok(start >= 0 && end > start, `the sheet page has ${from}`);
  return PAGE_FILE.slice(start, end);
};

const store = () => { const held = new Map(); return { getItem: (k) => (held.has(k) ? held.get(k) : null), setItem: (k, v) => { held.set(k, String(v)); }, removeItem: (k) => held.delete(k) }; };

// The sheet page's list and Send, cut from the page, for the address `hash` over the index `index`.
function sheetPage(hash, index, { storage = store() } = {}) {
  const world = { sends: [], answers: [], storage, done: [], timers: [], dock: { hidden: false }, fields: { send: { disabled: false, textContent: '' }, meta: { textContent: '' }, why: { textContent: '', classList: { toggle: (_, on) => { world.bad = on; } } } }, backLink: { href: 'index.html#s=aaaaaaaa', dataset: {} } };
  const stubs = { fillPick: () => {}, paintAsOf: () => {}, render: () => {}, renderDock: () => {}, fmtWhen: (at) => `T${at}`, answers: {}, window: { scrollY: 0, scrollTo: () => {} } };
  const busy = { on: false };
  const sandbox = {
    ...stubs,
    location: { hash }, sessionStorage: storage, URLSearchParams, Intl, Date, Math, Number, String, Array, Boolean, Object, JSON, Map, Set, encodeURIComponent, crypto: crypto.webcrypto,
    setTimeout: (run) => { world.timers.push(run); return 0; },
    document: { getElementById: (id) => world.fields[id], querySelector: (selector) => (selector === '.title a' ? world.backLink : selector === '.dock' ? world.dock : (world.querySelectors || {})[selector] || null), body: { classList: { add: () => {} } } },
    HOSTED: false, state: { q: 0 }, data: { index }, link: { pane: {}, result: null },
    storeKey: (q) => `tr-q:${q.session}:${Math.round(q.at || 0)}`,
    message: () => world.text,
    sendOnce: { begin: () => { busy.on = true; return true; }, done: (...a) => { busy.on = false; world.done.push(a); }, failed: () => { busy.on = false; }, busy: () => busy.on, sentFor: () => null },
    hosted: { object: async (entry) => world.objects[entry.object] },
    live: { served: true, send: async (sid, text, images, other) => {
      world.sends.push({ sid, text, machine: other && other.machine, sendId: other && other.sendId });
      const answer = world.answers.shift() || { label: 'alpha' };
      if (answer instanceof Error) throw answer;
      return answer;
    } },
  };
  vm.createContext(sandbox);
  vm.runInContext(MACHINES_JS, sandbox);
  vm.runInContext([
    part('/* rules:start', '/* rules:end */'),
    part('const addressed = ', 'qs = data.questionnaires.filter'),
    part('const machineList = ', 'function renderSend()'),
    part('function renderSend()', 'const tabStore = '),
    part('const tabStore = ', 'async function sendAnswers()'),
    part('async function sendAnswers()', 'function render'),
    part('const inConversation = ', 'async function openSheet'),
    part('async function openSheet', '\n  {\n'),
    part('async function takeIndex', '// A sealed copy is opened first'),
    part('const idle = ', 'if (!HOSTED) live.poll'),
    part('function paintHead', 'function render()'),
    'var qs = []; var page = { list: (index) => (qs = hostedList(index)), whole: (index) => wholeFar(index), open: openSheet, send: sendAnswers, paint: renderSend, take: takeIndex, shown: () => qs[state.q], head: paintHead };',
  ].join('\n'), sandbox);
  // The page's own start: the first list from the index, and what a later build runs (the lite page's `liveRefresh`).
  world.start = async (next) => {
    Object.assign(sandbox, { openLinked: () => {}, liveRefresh: null });
    sandbox.hosted.index = async () => next();
    vm.runInContext(part('// A sealed copy is opened first', '\n  }\n  // Served, the sheet takes in'), sandbox);
    await new Promise((resolve) => setImmediate(resolve));
  };
  return Object.assign(world, sandbox.page, { sandbox });
}

const far = (status = 'up', caps = ['send']) => ({
  conversations: [{ id: A, ids: [A], machine: 'sigma', pane: { label: 'alpha', herdr: 'work', status: 'idle', live: true } }, { id: 'aaaaaaaa-9999-4999-8999-999999999999', ids: ['aaaaaaaa-9999-4999-8999-999999999999'], pane: null }],
  machines: [{ id: 'mac', label: 'The Mac', self: true, status: 'up' }, { id: 'sigma', label: 'sigma-1', status, caps }],
  sheets: { [A]: { object: `m/sigma/a/${A}.json`, stamp: 'b'.repeat(16), list: [{ at: 1796637605, open: 1, title: 'Two calls' }] }, 'aaaaaaaa-9999-4999-8999-999999999999': { object: 'a/x.json', stamp: 'c'.repeat(16), list: [{ at: 1, open: 1, title: 'the Mac\'s' }] } },
});
const texts = (world) => world.fields.why.textContent;

test('the sheet page: an address with &m= lists that machine\'s conversation only, one without it this machine\'s', () => {
  // (through JSON: the page's arrays are of the vm's realm)
  const at = (hash) => JSON.parse(JSON.stringify(sheetPage(hash, far()).list(far()).map((q) => [q.session.slice(0, 13), q.machine || ''])));
  assert.deepEqual(at('#s=aaaaaaaa&m=sigma'), [['aaaaaaaa-1111', 'sigma']]);
  assert.deepEqual(at('#q=aaaaaaaa:1796637605&m=sigma'), [['aaaaaaaa-1111', 'sigma']]);
  assert.deepEqual(at('#s=aaaaaaaa'), [['aaaaaaaa-9999', '']]);
  assert.equal(at('').length, 2);
});

test('the sheet page sends a far sheet\'s answers to its machine with a send id, whatever the sheet\'s object says of the session', async () => {
  const world = sheetPage('#s=aaaaaaaa&m=sigma', far());
  const [q] = world.list(far());
  world.objects = { [q.sheet.object]: sheetObject(OTHER) };
  await world.open(q);
  assert.equal(q.session, A);
  assert.equal(q.machine, 'sigma');
  world.text = 'P1=left';
  world.paint();
  assert.equal(world.fields.send.disabled, false);
  assert.equal(texts(world), 'Send goes straight to alpha in Herdr work on sigma-1.');
  await world.send();
  assert.equal(world.sends.length, 1);
  assert.deepEqual([world.sends[0].sid, world.sends[0].machine], [A, 'sigma']);
  assert.match(world.sends[0].sendId, /^[0-9A-Za-z_-]{8,}$/);
  assert.match(texts(world), /^Sent to alpha at \d\d:\d\d\.$/);
});

test('the sheet page: a Send with no answer is "not confirmed" and the next try carries the same id, so sigma types it once', async () => {
  const world = sheetPage('#s=aaaaaaaa&m=sigma', far());
  world.list(far());
  world.text = 'P1=left';
  world.answers.push(Object.assign(new Error('Not confirmed: sigma-1 did not answer. It may have been sent.'), { status: 504, code: 'peer_unconfirmed' }));
  await world.send();
  assert.equal(world.bad, true);
  assert.equal(texts(world), 'Not confirmed: sigma-1 did not answer. It may have been sent.');
  world.answers.push({ label: 'alpha', already: true, at: 1796637605 });
  await world.send();
  assert.equal(world.sends[1].sendId, world.sends[0].sendId);
  assert.match(texts(world), /^Already sent at \d\d:\d\d: the first try reached sigma-1\. Nothing was typed again\.$/);
  world.text = 'P1=right';
  await world.send();
  assert.notEqual(world.sends[2].sendId, world.sends[0].sendId, 'other words are a new message');
});

test('the sheet page: a warning to look at the pane outlasts the message timer, and a plain refusal does not', async () => {
  const ledger = 'A message with this id was being typed at 14:02 and it is not known whether it reached the pane, so nothing was typed again. Look at the pane; send it again only if it is not there.';
  const after = async (hash, answers) => {
    const world = sheetPage(hash, far());
    const [q] = world.list(far());
    world.sandbox.link.pane = { [q.session]: { label: 'alpha', herdr: 'work', status: 'idle' } };
    world.text = 'P1=left';
    for (const answer of answers) { world.answers.push(answer); await world.send(); }
    world.timers.splice(0).forEach((run) => run());
    return [texts(world), world.fields.send.disabled];
  };
  const unanswered = Object.assign(new Error('Not confirmed.'), { status: 504, code: 'peer_unconfirmed' });
  const maybe = Object.assign(new Error(ledger), { status: 409, code: 'maybe_sent' });
  assert.deepEqual(await after('#s=aaaaaaaa&m=sigma', [unanswered, maybe]), [ledger, false]);
  for (const hash of ['#s=aaaaaaaa&m=sigma', '#s=aaaaaaaa']) {
    const [said] = await after(hash, [{ label: 'alpha', delivery: { state: 'not_delivered' } }]);
    assert.equal(said, 'alpha did not take these answers. Check the pane before you send them again.', hash);
  }
  const [refused] = await after('#s=aaaaaaaa&m=sigma', [Object.assign(new Error('The pane is busy.'), { status: 409, code: 'busy' })]);
  assert.equal(refused, 'Send goes straight to alpha in Herdr work on sigma-1.');
});

test('the sheet page: a pane that did not take the line is not "Sent", on either machine', async () => {
  for (const hash of ['#s=aaaaaaaa&m=sigma', '#s=aaaaaaaa']) {
    const world = sheetPage(hash, far());
    const [q] = world.list(far());
    world.sandbox.link.pane = { [q.session]: { label: 'alpha', herdr: 'work', status: 'idle' } };
    world.text = 'P1=left';
    world.answers.push({ label: 'alpha', delivery: { state: 'not_delivered' } });
    await world.send();
    assert.equal(world.done.length, 0, hash);
    assert.match(texts(world), /did not take these answers/, hash);
  }
});

test('the sheet page: Send is off for a far sheet with no live pane there, a down or older machine, each with its reason', () => {
  const why = (index) => { const world = sheetPage('#s=aaaaaaaa&m=sigma', index); world.list(index); world.text = 'P1=left'; world.paint(); return [world.fields.send.disabled, texts(world)]; };
  const closed = far();
  closed.conversations[0].pane.live = false;
  assert.deepEqual(why(closed), [true, 'No live Herdr pane of sigma-1 runs this session, so Send is off. Copy still works.']);
  assert.deepEqual(why(far('down')), [true, 'sigma-1 is not reachable: Send is off, nothing is queued.']);
  assert.deepEqual(why(far('up', [])), [true, 'sigma-1\'s copy of the node is older than this one and cannot take a Send yet: copy it again. Copy still works.']);
  const blocked = far();
  blocked.conversations[0].pane.status = 'blocked';
  assert.deepEqual(why(blocked), [true, 'alpha is waiting at a permission prompt or question. Answer it in Herdr first.']);
});

test('the sheet page of a far conversation lists every sheet of it, not only the newest lines the list names, so a reply\'s button opens its own', async () => {
  const world = sheetPage('#q=aaaaaaaa:100&m=sigma', far());
  const newest = sheetObject(A).questionnaires[0];
  const older = { ...newest, at: 100, title: 'The older one', sent: { P1: 'left' } };
  world.objects = { [`m/sigma/a/${A}.json`]: { questionnaires: [older, newest] } };
  const listed = world.list(await world.whole(far()));
  assert.deepEqual(JSON.parse(JSON.stringify(listed.map((q) => [q.at, q.open, q.title]))), [[1796637605, 1, 'Two calls'], [100, 0, 'The older one']]);
  // an object that cannot be had leaves the list's own lines; this machine's sheets are listed whole already
  world.objects = {};
  assert.equal(world.list(await world.whole(far())).length, 1);
});

test('the sheet page\'s first list, and the list after each build, hold every sheet of the far conversation', async () => {
  const world = sheetPage('#s=aaaaaaaa&m=sigma', far());
  world.querySelectors = { 'meta[name="template"]': { content: 't' } };
  const newest = sheetObject(A).questionnaires[0];
  const sheets = (...at) => ({ questionnaires: at.map((n) => ({ ...newest, at: n })) });
  let index = { ...far(), as_of: 1, sheet_template: 't' };
  world.objects = { [`m/sigma/a/${A}.json`]: sheets(100, 1796637605) };
  await world.start(() => index);
  const shown = () => JSON.parse(JSON.stringify(world.sandbox.qs.map((q) => q.at)));
  assert.deepEqual(shown(), [1796637605, 100]);
  world.objects = { [`m/sigma/a/${A}.json`]: sheets(100, 200, 1796637605) };
  index = { ...index, as_of: 2 };
  await world.sandbox.liveRefresh();
  assert.deepEqual(shown(), [1796637605, 200, 100]);
});

test('the sheet page: a box opened while a newer far sheet is on its way is not redrawn, and the next round takes the sheet', async () => {
  for (const hash of ['#s=aaaaaaaa&m=sigma', '']) {
    const world = sheetPage(hash, far());
    world.querySelectors = { 'meta[name="template"]': { content: 't' } };
    const newest = sheetObject(A).questionnaires[0], object = `m/sigma/a/${A}.json`;
    let index = { ...far(), as_of: 1, sheet_template: 't' };
    delete index.sheets['aaaaaaaa-9999-4999-8999-999999999999'];
    world.objects = { [object]: { questionnaires: [newest] } };
    await world.start(() => index);
    await world.open(world.shown());
    let drawn = 0, arrive;
    world.sandbox.render = () => { drawn += 1; };
    // the far sheet changed, and the link is slow
    index = { ...index, as_of: 2, sheets: { [A]: { ...index.sheets[A], stamp: 'd'.repeat(16) } } };
    world.objects = { [object]: new Promise((resolve) => { arrive = resolve; }) };
    const round = world.sandbox.liveRefresh();
    await new Promise((resolve) => setImmediate(resolve));
    world.sandbox.document.activeElement = { tagName: 'TEXTAREA' };
    arrive({ questionnaires: [{ ...newest, sent: { P1: 'left' } }] });
    await round;
    assert.equal(drawn, 0, hash);
    assert.equal(world.sandbox.data.generated, 1, hash);
    world.sandbox.document.activeElement = null;
    world.objects = { [object]: { questionnaires: [{ ...newest, sent: { P1: 'left' } }] } };
    await world.sandbox.liveRefresh();
    assert.equal(drawn, 1, hash);
    assert.deepEqual(JSON.parse(JSON.stringify(world.shown().sent)), { P1: 'left' }, hash);
  }
});

test('the sheet page: a sheet that arrives, or fails, after another was picked leaves the picked one on screen', async () => {
  const newest = sheetObject(A).questionnaires[0];
  for (const [outcome, picks, shown] of [['arrives', false, 'cards of 1796637605'], ['arrives', true, 'cards of 6'], ['fails', true, 'cards of 6']]) {
    const world = sheetPage('', far());
    const main = [];
    Object.assign(world.fields, { meta: { textContent: '' }, main: { replaceChildren: (...nodes) => main.splice(0, main.length, ...nodes), append: (node) => main.push(node) } });
    world.backLink = { href: 'index.html', dataset: {} };
    Object.assign(world.sandbox, { fmtWhen: (at) => `T${at}`, paintReply: () => {}, $: (tag, cls, text) => text, viewCards: (q, into) => into.append(`cards of ${q.at}`) });
    vm.runInContext(part('function render()', '// ---------------------------------------------------------------- the original reply'), world.sandbox);
    let arrive, fail;
    world.objects = { slow: new Promise((resolve, reject) => { arrive = resolve; fail = reject; }) };
    world.sandbox.qs = [{ session: A, at: 1796637605, machine: 'sigma', cards: null, sheet: { object: 'slow' } }, { session: OTHER, at: 6, cards: [] }];
    world.sandbox.render();
    if (picks) { world.sandbox.state.q = 1; world.sandbox.render(); }
    if (outcome === 'arrives') arrive({ questionnaires: [newest] }); else fail(new Error('sigma-1 did not answer'));
    await new Promise((resolve) => setImmediate(resolve));
    assert.equal(main.join(' '), shown, `${outcome}, picked another: ${picks}`);
  }
});

test('the sheet page: a sheet picked while a newer index is on its way is still drawn, or says why not', async () => {
  const newest = sheetObject(A).questionnaires[0];
  for (const [outcome, shown] of [['arrives', 'cards of 1'], ['fails', 'Could not load this: no answer']]) {
    const world = sheetPage('', far());
    const main = [];
    Object.assign(world.fields, { meta: { textContent: '' }, main: { replaceChildren: (...nodes) => main.splice(0, main.length, ...nodes), append: (node) => main.push(node) } });
    world.backLink = { href: 'index.html', dataset: {} };
    Object.assign(world.sandbox, { fmtWhen: (at) => `T${at}`, paintReply: () => {}, $: (tag, cls, text) => text, viewCards: (q, into) => into.append(`cards of ${q.at}`) });
    vm.runInContext(part('function render()', '// ---------------------------------------------------------------- the original reply'), world.sandbox);
    world.list(far());
    world.objects = { [`m/sigma/a/${A}.json`]: { questionnaires: [newest] } };
    await world.open(world.shown());
    const next = { ...far(), as_of: 2 };
    next.sheets[A].stamp = 'd'.repeat(16);
    let arriveFirst, arrive, fail;
    world.objects = { [`m/sigma/a/${A}.json`]: new Promise((resolve) => { arriveFirst = resolve; }), 'a/x.json': new Promise((resolve, reject) => { arrive = resolve; fail = reject; }) };
    const round = world.take(next);
    world.sandbox.state.q = 1;
    world.sandbox.render();
    arriveFirst({ questionnaires: [newest] });
    await round;
    if (outcome === 'arrives') arrive({ questionnaires: [{ ...newest, at: 1 }] }); else fail(new Error('no answer'));
    await new Promise((resolve) => setImmediate(resolve));
    assert.equal(main.join(' '), shown, outcome);
  }
});

test('the sheet page: an older index whose sheet arrives last does not replace a newer one', async () => {
  const world = sheetPage('#s=aaaaaaaa&m=sigma', far());
  const newest = sheetObject(A).questionnaires[0], object = `m/sigma/a/${A}.json`;
  const index = (asOf, stamp) => { const made = far(); made.sheets[A].stamp = stamp.repeat(16); return { ...made, as_of: asOf }; };
  world.list(far());
  let arrive;
  world.objects = { [object]: new Promise((resolve) => { arrive = resolve; }) };
  const older = world.take(index(2, 'd'));
  world.objects = { [object]: { questionnaires: [{ ...newest, sent: { P1: 'right' } }] } };
  await world.take(index(3, 'e'));
  arrive({ questionnaires: [{ ...newest, sent: { P1: 'left' } }] });
  await older;
  assert.equal(world.sandbox.data.generated, 3);
  assert.deepEqual(JSON.parse(JSON.stringify(world.shown().sent)), { P1: 'right' });
});

test('the sheet page reads a far sheet again once its machine is back, when what it holds was the near node\'s kept copy', async () => {
  const world = sheetPage('#s=aaaaaaaa&m=sigma', far());
  const sheet = sheetObject(A), object = `m/sigma/a/${A}.json`;
  world.list(far('down'));
  world.objects = { [object]: { ...sheet, peer_cached_at: 1796637000 } };   // as hosted.js marks a copy the node answered from its cache
  await world.open(world.shown());
  assert.equal(world.shown().cachedAt, 1796637000);
  // still down: the copy stays
  await world.take({ ...far('down'), as_of: 2 });
  assert.equal(world.shown().cards.length, 1);
  assert.equal(world.shown().cachedAt, 1796637000);
  // back, with the same stamp: the far keyboard had answered P1 meanwhile
  world.objects = { [object]: { questionnaires: [{ ...sheet.questionnaires[0], sent: { P1: 'left' } }] } };
  await world.take({ ...far(), as_of: 3 });
  assert.deepEqual(JSON.parse(JSON.stringify(world.shown().sent)), { P1: 'left' });
  assert.equal(world.shown().cachedAt, undefined);
});

test('the sheet page: under the title, a kept copy says as of when, and the way back from a far sheet names the whole session id', () => {
  const world = sheetPage('#s=aaaaaaaa&m=sigma', far());
  world.sandbox.fmtWhen = (at) => `T${at}`;
  world.fields.meta = { textContent: '' };
  world.backLink = { href: 'index.html#s=aaaaaaaa', dataset: {} };
  world.head({ session: A, at: 5 });
  assert.equal(world.fields.meta.textContent, 'aaaaaaaa · asked T5');
  assert.equal(world.backLink.href, 'index.html#s=aaaaaaaa', 'a sheet of this machine keeps the address it had');
  world.head({ session: A, at: 5, machine: 'sigma', cachedAt: 9 });
  assert.match(world.fields.meta.textContent, /^sigma-1 · .* · asked T5 · as of T9$/);
  // the whole id: a session of this machine with the same beginning must not open instead
  assert.equal(world.backLink.href, `index.html#s=${A}`);
});

test('the sheet page: every sheet of a far conversation is as of when its object was fetched, not as of when the sheet was picked', async () => {
  const index = far();
  index.sheets[A].list = [{ at: 200, open: 1, title: 'The newer one' }, { at: 100, open: 1, title: 'Two calls' }];
  const world = sheetPage('#s=aaaaaaaa&m=sigma', index);
  const card = sheetObject(A).questionnaires[0];
  const held = { questionnaires: [{ ...card, at: 200 }, { ...card, at: 100 }] };   // hosted.object hands every caller the one object it holds for a stamp
  world.objects = { [`m/sigma/a/${A}.json`]: held };
  let now = 1000;
  world.sandbox.Date = { now: () => now * 1000 };
  const [newer, older] = world.list(await world.whole(index));
  now = 2000;
  await world.open(newer);
  index.machines = far('down').machines;
  now = 5000;
  await world.open(older);
  for (const sheet of [newer, older]) {
    world.head(sheet);
    assert.match(world.fields.meta.textContent, / · as of T1000$/, `the sheet asked at ${sheet.at}`);
  }
});

test('the sheet page: the way back leaves a far conversation with its sheet, also when this machine\'s next sheet cannot be loaded', async () => {
  const world = sheetPage('', far());
  const main = [];
  Object.assign(world.fields, { meta: { textContent: '' }, main: { replaceChildren: (...nodes) => main.splice(0, main.length, ...nodes), append: (node) => main.push(node) } });
  world.backLink = { href: 'index.html', dataset: {} };
  Object.assign(world.sandbox, { fmtWhen: (at) => `T${at}`, paintReply: () => {}, $: (tag, cls, text) => text });
  vm.runInContext(part('function render()', '// ---------------------------------------------------------------- the original reply'), world.sandbox);
  world.head({ session: A, at: 5, machine: 'sigma' });
  world.head({ session: OTHER, at: 6 });
  assert.equal(world.backLink.href, 'index.html');
  world.head({ session: A, at: 5, machine: 'sigma' });
  world.objects = {};
  world.sandbox.qs = [{ session: OTHER, at: 6, cards: null, sheet: { object: 'gone' } }];
  world.sandbox.render();
  await new Promise((resolve) => setImmediate(resolve));
  assert.match(main.join(' '), /^Could not load this: /);
  assert.equal(world.backLink.href, 'index.html');
  assert.equal(world.fields.meta.textContent, 'dddddddd · asked T6');
});

test('the sheet page: a kept copy older than the list keeps the newer line, whose button says it is not in the copy and draws no other sheet', async () => {
  const index = far('down');
  index.sheets[A].list = [{ at: 200, open: 1, title: 'The newer one' }, { at: 100, open: 1, title: 'Two calls' }];
  const world = sheetPage('#q=aaaaaaaa:200&m=sigma', index);
  const kept = { ...sheetObject(A).questionnaires[0], at: 100 };
  world.objects = { [`m/sigma/a/${A}.json`]: { questionnaires: [kept], peer_cached_at: 1796637000 } };
  const listed = world.list(await world.whole(index));
  assert.deepEqual(JSON.parse(JSON.stringify(listed.map((q) => [q.at, q.title]))), [[200, 'The newer one'], [100, 'Two calls']]);
  const main = [];
  Object.assign(world.fields, { meta: { textContent: '' }, pick: {}, main: { replaceChildren: (...nodes) => main.splice(0, main.length, ...nodes), append: (node) => main.push(node) } });
  world.backLink = { href: 'index.html', dataset: {} };
  Object.assign(world.sandbox, { fmtWhen: (at) => `T${at}`, paintReply: () => {}, $: (tag, cls, text) => text, pick: {}, live: { served: true } });
  vm.runInContext([
    part('const reopenedNow = ', 'function renderDock()'),
    part('function render()', '// ---------------------------------------------------------------- the original reply'),
    part('const wanted = ', 'if (!LAZY) openLinked();'),
    'openLinked();',
  ].join('\n'), world.sandbox);
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal(world.shown().at, 200);
  assert.equal(main.join(' '), 'Could not load this: this answer sheet is not in its conversation\'s copy any more');
  assert.equal(world.dock.hidden, true, 'no answer line or Send of another sheet stays under it');
  world.paint();
  assert.equal(world.fields.send.disabled, true);
});

test('the sheet page: cards it read while the machine was up say how old they are once it stops, and lose the note when it is back', async () => {
  const world = sheetPage('#s=aaaaaaaa&m=sigma', far());
  world.sandbox.fmtWhen = (at) => `T${at > 0 ? '+' : '?'}`;
  world.fields.meta = { textContent: '' };
  world.backLink = { href: 'index.html#s=aaaaaaaa', dataset: {} };
  world.objects = { [`m/sigma/a/${A}.json`]: sheetObject(A) };
  world.list(far());
  await world.open(world.shown());
  world.head(world.shown());
  assert.doesNotMatch(world.fields.meta.textContent, /as of/, 'up: the cards are that machine\'s of now');
  // sigma-1 stops: the page keeps the cards it holds and asks for nothing
  await world.take({ ...far('down'), as_of: 2 });
  assert.match(world.fields.meta.textContent, / · as of T\+$/);
  await world.take({ ...far(), as_of: 3 });
  assert.doesNotMatch(world.fields.meta.textContent, /as of/);
});

// ------------------------------------------------------------------------------------------------- the reader page's card

const READER = fs.readFileSync(path.join(__dirname, 'prototype', 'template.html'), 'utf8');

test('the reader page: no "Sheet" mark for another machine\'s conversation, and its sheet link names the machine', () => {
  const line = (name) => { const at = READER.indexOf(`\n  const ${name} = `); assert.ok(at >= 0, name); return READER.slice(at, READER.indexOf('\n', at + 1)); };
  const offered = vm.runInNewContext(`${line('SHEET_HINT')}\n${line('sheetFixOffered')}\n(sid) => sheetFixOffered({ reply: 'r', sheet: 'x', verdict: 'needs-you' }, sid)`,
    { canLive: true, flagKey: () => 'k', machineOfSession: (id) => (id === 'far' ? 'sigma' : null), Boolean });
  assert.equal(offered('near'), true);
  assert.equal(offered('far'), false);
  // a far link only where that machine offers the sheet, and it names the machine
  const linkOf = vm.runInNewContext(`${line('sheetLinkOf')}\n(ex, sid) => JSON.stringify(sheetLinkOf(ex, sid))`,
    { data: { sheets: { 'far-offered': {} } }, machineOfSession: (id) => (id.startsWith('far') ? 'sigma' : null), sessionOf: (id) => ({ id }), Boolean, JSON, encodeURIComponent });
  const at = (sid, ex = { sheet: 'x' }) => JSON.parse(linkOf(ex, sid));
  assert.deepEqual(at('near'), { offered: true, suffix: '' });
  assert.deepEqual(at('far-offered'), { offered: true, suffix: '&m=sigma' });
  assert.deepEqual(at('far-old-node'), { offered: false, suffix: '&m=sigma' });
  assert.equal(at('far-offered', {}).offered, false);
});

test('the reader page: the address bar keeps the whole session id of another machine\'s conversation, and eight characters of its own', () => {
  const address = vm.runInNewContext(`${fs.readFileSync(path.join(__dirname, 'prototype', 'address.js'), 'utf8')}\naddress`, { String, Array, URL });
  const start = READER.indexOf('\n  function setAddress()'), end = READER.indexOf('\n  }\n', start) + 4;
  assert.ok(start >= 0 && end > start);
  const shown = (session) => {
    let url = '';
    vm.runInNewContext(`${READER.slice(start, end)}\nsetAddress();`, { address, data: { sessions: [session] }, state: { session: 0, view: 'read', doc: null }, location: { pathname: '/p', search: '' }, history: { replaceState: (a, b, to) => { url = to; } }, onFilePage: () => false, Boolean });
    return url;
  };
  assert.equal(shown({ id: A, machine: 'sigma' }), `#s=${A}`);
  assert.equal(shown({ id: A }), '#s=aaaaaaaa');
  assert.equal(address.parse(shown({ id: A, machine: 'sigma' })).session, A, 'and the page reads it back');
});
