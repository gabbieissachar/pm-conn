'use strict';

// node --test setup/transcript-reader/peerhostile.test.js
// Slice S1 must test the boundary with hostile answers from a peer (spec 5.6): what another machine's node can make this one do or show when its own administrators write every byte it
// answers. Part one is the shapes (peershape.js) fed hostile values directly; part two is the whole path, a stub far node that lies, through the link supervisor (peers.js) to the
// bytes the page is given (the cache), and to what the supervisor sends the far node (nothing of this machine). No TCP listener, no network, no secret-looking file.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const zlib = require('zlib');
const shape = require('./peershape');
const peers = require('./peers');
const { A, B, tmp, object, turn, stubNode, until } = require('./peerkit');

const SELF = { id: 'mac', label: 'The Mac', tier: 'private' };
const TOKEN = 'ab'.repeat(32);
const HELLO = { status: 'ok', api: 1, machine: { id: 'sigma', label: 'sigma-1', tier: 'shared' }, commit: 'e'.repeat(40), started: 1, now: Date.now() / 1000, token: TOKEN };
const entry = (id, extra = {}) => ({ id, ids: [id], home: 'main', where: '/home/x', file: '/home/x/a.jsonl', last: 1796637600, order: 1796637600, turns: 1, needs: 0, reopened: false, stamp: 'abcdef0123456789', bytes: 10, pane: null, ...extra });
const list = (sessions, extra = {}) => ({ status: 'ok', api: 1, machine: { id: 'sigma', label: 'sigma-1', tier: 'shared' }, as_of: 1796637600, rev: 'abcdef0123456789', sessions, ...extra });
const polluted = () => ({}).polluted === undefined && Object.prototype.polluted === undefined;
// JSON.parse makes a real own "__proto__" key, as a hostile answer would.
const parse = (text) => JSON.parse(text);

// ------------------------------------------------------------------------------------------------------------------------------------------ the shapes

test('a leader record: the home folder and each task\'s name and state cross; the board, an id that is not a task id and anything unlisted never do', () => {
  const tasks = `{"fix-1":{"title":"${'t'.repeat(500)}","state":"In flight","archived":true,"more":3,"board":"b","evil":1},"cut.2_x":{"more":2},"odd":{"title":5,"state":["x"],"more":-1},`
    + '"text":"not a record","has space":{"title":"x"},"../up":{"title":"x"},"a/b":{"title":"x"},"constructor":{"title":"x"},"__proto__":{"polluted":1}}';
  const raw = parse(`{"id":"${A}","exchanges":[],"leader":{"dir":"~/fm","board":"11111111-1111-4111-8111-111111111111","evil":{"x":1},"tasks":${tasks}}}`);
  const { value, detail } = shape.shapeConversation(raw, { id: A });
  assert.deepEqual(value.leader, { dir: '~/fm', tasks: { 'fix-1': { title: 't'.repeat(200), state: 'In flight', more: 3 }, 'cut.2_x': { more: 2 }, odd: {} } });
  assert.equal(detail.tasks, 6, 'the value that is no record and the five ids that are not task ids');
  assert.ok(polluted(), 'no prototype was changed');
  const of = (leader) => shape.shapeConversation({ id: A, exchanges: [], leader }, { id: A }).value.leader;
  for (const leader of [null, 'x', [], { tasks: {} }, { dir: 7, tasks: {} }]) assert.equal(of(leader), undefined, `no record: ${JSON.stringify(leader)}`);
  assert.deepEqual(of({ dir: '~/fm', tasks: [1] }), { dir: '~/fm' }, 'a list of tasks is no tasks');
  const many = Object.fromEntries(Array.from({ length: 10005 }, (_, i) => ['t' + i, { title: 'x' }]));
  const cut = shape.shapeConversation({ id: A, exchanges: [], leader: { dir: '~/fm', tasks: many } }, { id: A });
  assert.equal(Object.keys(cut.value.leader.tasks).length, 10000);
  assert.equal(cut.detail.tasks, 5);
});

test('hello: only the named fields, of the named types; a token that is not 64 hex letters, a missing machine or a wrong tier is refused whole', () => {
  const ok = shape.shapeHello(parse(JSON.stringify({ ...HELLO, evil: { a: 1 }, __proto__x: 1 })));
  assert.deepEqual(Object.keys(ok.value).sort(), ['api', 'commit', 'machine', 'now', 'started', 'token']);
  for (const bad of [{ ...HELLO, token: 'short' }, { ...HELLO, token: undefined }, { ...HELLO, machine: undefined }, { ...HELLO, machine: { id: 'Bad Name', tier: 'shared' } }, { ...HELLO, machine: { id: 'sigma', tier: 'root' } },
    { ...HELLO, api: '1' }, { ...HELLO, api: 1.5 }, null, [], 'text', 7]) {
    assert.throws(() => shape.shapeHello(parse(JSON.stringify(bad === undefined ? null : bad))), shape.ShapeError, JSON.stringify(bad));
  }
  const odd = shape.shapeHello(parse(JSON.stringify({ ...HELLO, commit: 'not a commit', started: 'yesterday', now: null }))).value;
  assert.equal('commit' in odd, false, 'a commit that is not a commit id is left out, not trusted');
  assert.equal('started' in odd, false);
});

test('the list: sessions that are not well-formed are left out and counted; a list that is not a list, or has no revision, is refused whole', () => {
  const huge = Array.from({ length: shape.MAX_SESSIONS + 50 }, (_, i) => entry(`${String(i).padStart(8, '0')}-1111-4111-8111-111111111111`));
  const got = shape.shapeList(parse(JSON.stringify(list([entry(A), entry('not-an-id'), entry(B, { stamp: 'zz' }), entry(`${A}\n`), 7, null, 'x', { id: A }, entry('cccccccc-3333-4333-8333-333333333333', { ids: 'x', turns: -4, last: 'now', pane: 'closed' })]))));
  assert.deepEqual(got.value.sessions.map((s) => s.id), [A, 'cccccccc-3333-4333-8333-333333333333']);
  assert.equal(got.dropped, 7, 'seven that were not sessions');
  const c = got.value.sessions[1];
  assert.equal('ids' in c, false, 'a field of the wrong type is left out');
  assert.equal('turns' in c, false, 'and so is a negative count');
  assert.equal('last' in c, false);
  assert.equal('pane' in c, false);
  assert.equal(shape.shapeList(parse(JSON.stringify(list(huge)))).value.sessions.length, shape.MAX_SESSIONS, 'a list longer than the cap is cut');
  for (const bad of [list('nope'), { ...list([]), rev: 'x' }, { ...list([]), machine: null }, { sessions: [] }, null]) assert.throws(() => shape.shapeList(bad), shape.ShapeError);
});

test('a conversation: unknown fields, wrong types and what is not passed on (a leader record with no folder) are dropped; the files it names are kept only as well-formed ids of the far node; the text is kept as text', () => {
  const hostile = parse(JSON.stringify({
    id: A, ids: [A, 'x'], home: 'main', file: '/home/x/a.jsonl', where: '/home/x', agent: 'codex', leader: { board: 'x', tasks: [1] },
    documents: { aaaaaaaaaa: { id: 'aaaaaaaaaa', name: 'config', path: '/Users/me/notes/plan.md', dir: '~/notes', text: 'not passed on', kind: 'md', evil: 1 }, 'mac.bbbbbbbbbb': { id: 'mac.bbbbbbbbbb', name: 'x', path: '/x' }, cccccccccc: { id: 'dddddddddd', name: 'mismatch', path: '/x' }, eeeeeeeeee: { id: 'eeeeeeeeee', path: '/no name' }, __proto__: { polluted: 1 } }, constructor: { prototype: { polluted: 1 } }, evil: 1,
    exchanges: [
      { ...turn('hello', 'world'), documents: ['aaaaaaaaaa', 'mac.bbbbbbbbbb', 'x', 7], input_documents: ['aaaaaaaaaa'], sheet: 'aaaaaaaa:1', sheet_cards: [{ q: 1 }], sheet_count: 2, typed: { state: 'open' }, events: [1], rule: 'x', evil: 'yes', __proto__: { polluted: 1 } },
      { input: { not: 'a string' }, reply: 42, at: 'noon', tools: -1, steps: 'not a list', folded: 'yes', uid: 'u'.repeat(500) },
      'not an object', null, [], 7,
      { input: '<img src=x onerror="window.pwned=1"> <script>window.pwned=2</script> [x](javascript:window.pwned=3)', reply: '</script><script>window.pwned=4</script>' },
    ],
  }));
  const { value, dropped, detail } = shape.shapeConversation(hostile, { id: A });
  assert.deepEqual(Object.keys(value).sort(), ['agent', 'documents', 'exchanges', 'file', 'home', 'id', 'ids', 'where']);
  assert.deepEqual(value.ids, [A], 'an id that is not an id is left out of the list');
  assert.deepEqual(value.documents, { aaaaaaaaaa: { id: 'aaaaaaaaaa', name: 'config', path: '/Users/me/notes/plan.md', dir: '~/notes', kind: 'md' } }, 'a file is kept by its far-node id with the fields the page reads; an id of another machine, one that does not match its key and one with no name are not files');
  assert.equal(detail.documents, 3);
  assert.equal(value.exchanges.length, 3, 'the three that are objects');
  assert.equal(detail.exchanges, 4, 'and the four that are not');
  assert.equal(dropped, 5 + 3 + 3 + 1, 'with the id that was not an id, the three documents that were not files, the three ids of a turn that were not ids and the card with no key');
  assert.deepEqual(value.exchanges[0].documents, ['aaaaaaaaaa'], 'a turn names a file only by an id of ten letters');
  assert.deepEqual(value.exchanges[0].input_documents, ['aaaaaaaaaa']);
  const [first, second, third] = value.exchanges;
  for (const key of Object.keys(shape.INERT)) assert.equal(key in first, false, key + ' is not passed on');
  assert.equal(JSON.stringify(value.documents).includes('not passed on'), false, 'a file\'s text is never passed on');
  assert.equal('evil' in first, false);
  assert.equal(first.input, 'hello');
  assert.deepEqual(Object.keys(second), [], 'a wrong type is left out, and so is a turn id longer than the builder writes');
  // text is text: kept exactly, and never turned into anything else
  assert.equal(third.input, '<img src=x onerror="window.pwned=1"> <script>window.pwned=2</script> [x](javascript:window.pwned=3)');
  assert.equal(third.reply, '</script><script>window.pwned=4</script>');
  assert.ok(polluted(), 'no prototype was changed');
  assert.equal(JSON.stringify(value).includes('polluted'), false);
  assert.throws(() => shape.shapeConversation(hostile, { id: B }), shape.ShapeError, 'the conversation asked for');
  assert.throws(() => shape.shapeConversation({ id: A }, { id: A }), shape.ShapeError, 'no turns: not a conversation');
});

test('a file record with no folder and an ask with no time are not passed on: the page draws both', () => {
  const file = { id: 'aaaaaaaaaa', name: 'plan.md', path: '/x/plan.md', dir: '~/x' };
  const { dir, ...noFolder } = file;
  assert.deepEqual(shape.shapeAnswer('dir-open', file).value, file);
  assert.throws(() => shape.shapeAnswer('dir-open', noFolder), shape.ShapeError);
  assert.deepEqual(shape.shapeConversation({ id: A, exchanges: [], documents: { aaaaaaaaaa: noFolder } }, { id: A }).value.documents, {});
  const ask = { id: 'p0123456789ab', session: A, tool: 'Bash', state: 'open', digest: 'ab'.repeat(12), at: 1796637600 };
  const { at, ...noTime } = ask;
  assert.deepEqual(shape.shapeAnswer('permissions', { rev: 1, asks: [ask, noTime, { ...ask, at: 1e300 }] }).value.asks, [ask]);
});

test('hidden messages: only a mark of a well-formed message with its times is passed on, with no other field', () => {
  const mark = { key: 'u123456789ab:reply', conv: A, at: 1796637600, hidden: 1796637600 };
  const hostile = [{ ...mark, machine: 'mac', text: 'x' }, { ...mark, key: 'u123456789ab' }, { ...mark, key: '"]{}:in' }, { ...mark, conv: '../x' }, { ...mark, at: 1e300 }, { ...mark, hidden: 'now' }, null, 7];
  const got = shape.shapeAnswer('hidden', { rev: 1, hidden: hostile, extra: true });
  assert.deepEqual(got.value, { rev: 1, hidden: [mark] });
  assert.equal(got.dropped, hostile.length - 1);
  assert.equal(shape.shapeAnswer('hidden', { rev: 1, hidden: Array.from({ length: 5001 }, () => mark) }).value.hidden.length, 5000);
  assert.throws(() => shape.shapeAnswer('hidden', { hidden: [] }), shape.ShapeError);
});

test('a time the page cannot draw is left out, and a turn id the page puts in a selector holds only what the builder writes', () => {
  // The page's formatters (new Intl.DateTimeFormat().format(new Date(s * 1000))) throw on a number outside what a Date holds: one hostile conversation must not blank the page.
  const draws = (seconds) => { try { new Intl.DateTimeFormat('en-GB').format(new Date(seconds * 1000)); return true; } catch { return false; } };
  const bad = [1e300, -1e20, -1, 8.65e12, 4e9 + 1, 1e10];
  for (const at of bad) assert.equal(draws(at) && at <= 4e9 && at >= 0, false, `${at} is a time the shape must refuse`);
  const raw = parse(JSON.stringify({ id: A, exchanges: [
    { ...turn('a', 'b'), at: 1e300, reply_at: -1e300, answered_at: 8.65e12, steps: [{ k: 'Bash', at: 1e300 }, { k: 'Read', at: 1796637600 }] },
    { ...turn('c', 'd'), at: 1796637600, reply_at: 1796637605 },
  ] }));
  const { value } = shape.shapeConversation(raw, { id: A });
  const [first, second] = value.exchanges;
  for (const key of ['at', 'reply_at', 'answered_at']) assert.equal(first[key], undefined, key);
  assert.deepEqual(first.steps.map((step) => step.at), [undefined, 1796637600]);
  assert.equal(second.at, 1796637600);
  assert.equal(second.reply_at, 1796637605);
  assert.equal(draws(second.at) && draws(second.reply_at), true);
  const hello = shape.shapeHello(parse(JSON.stringify({ ...HELLO, started: 1e300, now: -5 }))).value;
  assert.equal(hello.started, undefined);
  assert.equal(hello.now, undefined);
  const listed = shape.shapeList(parse(JSON.stringify({ ...list([{ ...entry(A), last: 1e300, order: -1 }]), as_of: 1e300 }))).value;
  assert.equal(listed.as_of, undefined);
  assert.equal(listed.sessions[0].last, undefined);
  assert.equal(listed.sessions[0].order, undefined);
  // a turn id with a quote, a bracket, a space or a backslash would break the page's attribute selector
  const uids = ['u"]x', "u'x", 'a b', 'a\\b', 'a]b', '', 'x'.repeat(65), 7, null, 'T0123-abc_9'];
  const turns = shape.shapeConversation(parse(JSON.stringify({ id: A, exchanges: uids.map((uid) => ({ ...turn('q', 'r'), uid })) })), { id: A }).value.exchanges;
  assert.deepEqual(turns.map((t) => t.uid), [undefined, undefined, undefined, undefined, undefined, undefined, undefined, undefined, undefined, 'T0123-abc_9']);
});

test('steps: every field is a string, a count or a flag under the builder\'s own names; objects, lists and unknown names are left out, so nothing nested gets through a step', () => {
  const deep = (n) => (n ? { a: deep(n - 1) } : 'end');
  const raw = parse(JSON.stringify({ id: A, exchanges: [{ steps: [
    { k: 'Bash', c: 'ls', d: parse('{"__proto__":{"polluted":1},"constructor":{"x":1},"ok":[1,2,{"deep":true}]}'), o: 5, zz: 'dropped', x: deep(20), p: Array.from({ length: 50 }, (_, i) => i), s: 'a line', l: 12 },
    { k: { evil: 1 } }, 'text', null,
  ], key_links: parse('{"__proto__":{"polluted":2},"k1":"t1","constructor":"c"}') }] }));
  const { value } = shape.shapeConversation(raw, { id: A });
  const steps = value.exchanges[0].steps;
  assert.equal(steps.length, 2);
  assert.deepEqual(Object.keys(steps[0]).sort(), ['c', 'k', 'l', 'o', 's'], 'the text, the count and the flag stay; an object or a list in their place does not');
  assert.equal(JSON.stringify(steps[1]), '{}', 'a step of fields of the wrong type is an empty step, not a way in');
  assert.deepEqual(value.exchanges[0].key_links, { k1: 't1' }, 'the one free-form field keeps short names only, and never a prototype\'s');
  assert.ok(polluted());
  assert.equal(JSON.stringify(value).includes('polluted'), false);
});

test('the caps: a text over its limit is cut, more turns than the cap are cut, and an answer that holds too many values is refused', () => {
  const long = 'x'.repeat(shape.MAX_ANSWER_BYTES / 10);
  const cut = shape.shapeConversation({ id: A, exchanges: [{ input: long, reply: long, label: 'l'.repeat(1000) }] }, { id: A }).value.exchanges[0];
  assert.equal(cut.input.length, 2 * 1024 * 1024);
  assert.equal(cut.label.length, 200);
  const many = shape.shapeConversation({ id: A, exchanges: Array.from({ length: shape.MAX_EXCHANGES + 10 }, () => ({ input: 'x' })) }, { id: A });
  assert.equal(many.value.exchanges.length, shape.MAX_EXCHANGES);
  const row = Array.from({ length: 500 }, () => 'x');   // one list shared by every turn: the answer is large in values and small in memory
  const wide = { id: A, exchanges: Array.from({ length: 8000 }, () => ({ narration: row })) };
  assert.throws(() => shape.shapeConversation(wide, { id: A }), /too many values/);
});

// ------------------------------------------------------------------------------------------------------------------------------------------ the whole path, with a far node that lies

// A stub that answers as the lane does, with what each test puts in `world`.
async function liar(world) {
  const seen = [];
  const stub = await stubNode((req, res) => {
    seen.push({ method: req.method, url: req.url, headers: { ...req.headers } });
    const send = (body, headers = {}, status = 200) => { res.writeHead(status, { 'content-type': 'application/json', ...headers }); res.end(typeof body === 'string' || Buffer.isBuffer(body) ? body : JSON.stringify(body)); };
    if (req.url === '/peer/v1/hello') { send(world.hello || HELLO); return; }
    if (req.headers['x-peer-token'] !== TOKEN) { send({ status: 'error' }, {}, 403); return; }
    if (req.url === '/peer/v1/sessions') { send(world.list || list([entry(A)])); return; }
    if (req.url.endsWith('/turns')) { if (world.turns) world.turns(req, res, send); else send(object(A)); return; }
    if (req.url === '/peer/v1/stream') { res.writeHead(200, { 'content-type': 'text/event-stream', 'content-encoding': 'identity' }); res.write('event: hello\ndata: {"api":1}\n\n'); if (world.stream) world.stream(res); return; }
    send({ status: 'error' }, {}, 404);
  });
  return Object.assign(stub, { seen });
}
function near(t, stub, extra = {}) {
  const outDir = tmp('near-');
  const supervisor = peers.create({ machine: SELF, links: [{ id: 'sigma', label: 'sigma-1', tier: 'shared', kind: 'socket', socket: stub.socket }], outDir, linkDir: tmp('lnk-'), backoff: () => 40, silenceMs: 2000, timeouts: { hello: 800, list: 800, object: 800 }, ...extra });
  supervisor.start();
  t.after(() => supervisor.stop());
  return { supervisor, outDir };
}
const state = (supervisor) => supervisor.machines().find((m) => m.id === 'sigma');

test('a far node that answers with hostile objects gives the page only what the shape lets through, and what it gave is not kept under another id', async (t) => {
  const world = { list: list([entry(A)]) };
  const stub = await liar(world);
  t.after(() => stub.stop());
  world.turns = (req, res, send) => send(`{"id":"${A}","__proto__":{"polluted":1},"documents":{"aaaaaaaaaa":{"id":"aaaaaaaaaa","name":"x.md","path":"/Users/me/x.md","dir":"~"}},"leader":{"board":"b"},"exchanges":[{"input":"<img src=x onerror=alert(1)>","reply":"ok","sheet":"cccccccc:9","evil":{"__proto__":{"polluted":2}}}]}`);
  const { supervisor, outDir } = near(t, stub);
  await until(() => state(supervisor).status === 'up');
  const read = await supervisor.object('sigma', A);
  const body = JSON.parse(read.bytes);
  assert.deepEqual(Object.keys(body).sort(), ['documents', 'exchanges', 'id']);
  assert.deepEqual(Object.keys(body.documents), ['sigma.aaaaaaaaaa'], 'every file id is bound to the machine that answered');
  assert.equal(body.documents['sigma.aaaaaaaaaa'].machine, 'sigma');
  assert.deepEqual(Object.keys(body.exchanges[0]).sort(), ['input', 'reply', 'sheet']);
  assert.equal(body.exchanges[0].sheet, 'aaaaaaaa:9', 'the sheet\'s address names this conversation, whatever session the far node wrote');
  assert.equal(body.exchanges[0].input, '<img src=x onerror=alert(1)>', 'text stays text');
  assert.ok(polluted());
  assert.equal(read.bytes.toString().includes('polluted'), false);
  // another conversation's object under the id asked for: refused, and nothing is cached under either id
  world.turns = (req, res, send) => send(object(B));
  world.list = list([entry(A, { stamp: '1111111111111111' })]);
  await until(() => supervisor.entry('sigma', A).stamp === '1111111111111111');
  await assert.rejects(supervisor.object('sigma', A), (error) => error.status === 502 && error.code === 'bad_answer');
  const kept = fs.readdirSync(path.join(outDir, 'peers', 'sigma', 's'));
  assert.equal(kept.some((name) => name.startsWith(B)), false, 'the object of an id that was not asked for is never kept');
});

test('a far node that sends a new revision with every event cannot make this node fetch its list without a pause', async (t) => {
  const world = { list: list([entry(A)]) };
  let timer = null, n = 0;
  world.stream = (res) => { timer = setInterval(() => { n += 1; res.write(`event: list\ndata: {"rev":"${String(n).padStart(16, '0')}"}\n\n`); }, 3); };
  const stub = await liar(world);
  t.after(() => { clearInterval(timer); return stub.stop(); });
  const { supervisor } = near(t, stub, { timeouts: { hello: 800, list: 800, object: 800, listGap: 300 } });
  await until(() => state(supervisor).status === 'up');
  const gets = () => stub.seen.filter((r) => r.url === '/peer/v1/sessions').length;
  const start = Date.now(), first = gets();
  await new Promise((resolve) => setTimeout(resolve, 1500));
  const fetched = gets() - first, spent = Date.now() - start;
  assert.ok(n > 100, `the stub sent ${n} events`);
  assert.ok(fetched <= Math.ceil(spent / 300) + 1, `${fetched} list fetches in ${spent} ms for ${n} events: at most one in 300 ms`);
  assert.ok(fetched >= 2, 'but it does keep up with a list that changes');
  assert.equal(state(supervisor).status, 'up');
});

test('an answer too big, a gzip that unpacks to far more than it says, and one that never ends are refused without filling memory or waiting for ever', async (t) => {
  const world = { list: list([entry(A, { stamp: '2222222222222222' })]) };
  const stub = await liar(world);
  t.after(() => stub.stop());
  const { supervisor } = near(t, stub);
  await until(() => state(supervisor).status === 'up');
  const bomb = zlib.gzipSync(Buffer.alloc(shape.MAX_ANSWER_BYTES + 5 * 1024 * 1024, 0x20));
  assert.ok(bomb.length < 200 * 1024, 'a small download that unpacks to more than the cap');
  world.turns = (req, res, send) => send(bomb, { 'content-encoding': 'gzip' });
  await assert.rejects(supervisor.object('sigma', A), (error) => error.code === 'too_big' && error.status === 502);
  world.turns = (req, res) => { res.writeHead(200, { 'content-type': 'application/json' }); res.write('{"id":"x","exchanges":['); };   // never ends
  const started = Date.now();
  await assert.rejects(supervisor.object('sigma', A), (error) => error.status === 503, 'a node that stops answering reads as not reachable');
  assert.ok(Date.now() - started < 4000);
  assert.equal(state(supervisor).status, 'up', 'one conversation that could not be read does not take the machine down');
});

test('a hello or a list that is too big, not JSON, or of the wrong shape marks the machine down with a reason, and never crashes the node', async (t) => {
  for (const [what, hello, listing] of [
    ['a hello over its cap', 'x'.repeat(shape.MAX_HELLO_BYTES + 100), null],
    ['a hello that is not JSON', '<html>login</html>', null],
    ['a list that is not JSON', null, 'not json'],
    ['a list of the wrong shape', null, JSON.stringify({ status: 'ok', sessions: 'x' })],
    ['a list that names another machine', null, JSON.stringify(list([entry(A)], { machine: { id: 'mac', label: 'The Mac', tier: 'private' } }))],
  ]) {
    const world = { hello: hello === null ? HELLO : hello, list: listing === null ? list([entry(A)]) : listing };
    const stub = await liar(world);
    const { supervisor } = near(t, stub);
    await until(() => state(supervisor).status === 'down' && state(supervisor).reason, { what: what + ' to be refused' });
    assert.equal(supervisor.merge({ as_of: 1, conversations: [] }).conversations.length, 0, what);
    supervisor.stop();
    await stub.stop();
  }
});

test('a stream that never ends an event, or sends nonsense, is dropped; nonsense in an event is ignored', async (t) => {
  const world = { list: list([entry(A)]), stream: (res) => { res.write('event: list\ndata: {not json}\n\n'); res.write('event: list\ndata: {"rev":42}\n\n'); res.write('event: nonsense\ndata: ' + 'x'.repeat(2_000_000)); } };
  const stub = await liar(world);
  t.after(() => stub.stop());
  const { supervisor } = near(t, stub);
  await until(() => state(supervisor).status === 'up');
  await until(() => state(supervisor).status === 'down' && /sigma-1: The stream sent too much/.test(state(supervisor).reason), { what: 'the endless event to be dropped', ms: 6000 });
});

test('what a link sends the far node is a short list of GETs under /peer/v1/ with the token and nothing else of this machine', async (t) => {
  const world = { list: list([entry(A)]) };
  const stub = await liar(world);
  t.after(() => stub.stop());
  const { supervisor } = near(t, stub);
  await until(() => state(supervisor).status === 'up');
  await supervisor.object('sigma', A);
  await new Promise((r) => setTimeout(r, 200));
  assert.ok(stub.seen.length >= 4);
  const allowed = new Set(['host', 'accept-encoding', 'accept', 'x-peer-token', 'connection']);
  for (const call of stub.seen) {
    assert.equal(call.method, 'GET');
    assert.match(call.url, /^\/peer\/v1\/(hello|sessions|stream|sessions\/[0-9a-f-]{36}\/turns)$/);
    for (const name of Object.keys(call.headers)) assert.ok(allowed.has(name), `a header this machine sends: ${name}`);
    assert.equal(call.headers.host, 'peer', 'no name of this machine, no address');
    if (call.url !== '/peer/v1/hello') assert.equal(call.headers['x-peer-token'], TOKEN);
    else assert.equal(call.headers['x-peer-token'], undefined, 'hello asks with no credential at all');
  }
  const sent = JSON.stringify(stub.seen);
  for (const word of ['passcode', 'cookie', 'authorization', 'Users', 'keychain', 'ssh', 'id_ed25519']) assert.equal(sent.includes(word), false, word);
});
