'use strict';

// node --test setup/transcript-reader/asks-phone.test.js
// Claude's permission prompts, question dialogs and plan approvals answered from a phone and from another machine (README, "Permission asks from Claude"): who is told of which, what a phone needs
// before an answer, and that the answer reaches the one hook call that asked. Whole nodes of the real api.js on unix sockets (peernode.js); a phone listener runs the real tailnet guard with only
// the sign-in step stood in. No TCP listener, no passcode file, no hook file, no secret-looking file.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const { fullNode, cuttableLink } = require('./peernode');
const { A, C, turn, object, until } = require('./peerkit');
const shape = require('./peershape');

const API = '/api/transcript-reader/';
const STEP_UP = 15 * 60 * 1000;
const DIALOGS = { 'x-transcript-reader-dialogs': '1' };   // what the page says, and a client that cannot show a question or a plan does not
const D = 'dddddddd-4444-4444-8444-444444444444';

const payload = (session, tool, input, extra = {}) => ({ session_id: session, cwd: '/lab/alpha', permission_mode: 'default', hook_event_name: 'PermissionRequest', tool_name: tool, tool_input: input, ...extra });
const BASH = { command: 'touch probe.txt' };
const QUESTION = { questions: [{ question: 'Which place?', header: 'Place', multiSelect: false, options: [{ label: 'Hill', description: 'up' }, { label: 'Lake', description: 'down', preview: '~~~\n~ lake\n~~~' }] }] };
const PLAN = { plan: '## Steps\n1. Write it.', planFilePath: '/lab/plan.md' };

// A hook call as the broker sees one: the node's pane is at a dialog while it waits.
function call(node, body, { hangs = false } = {}) {
  node.herdr.status = 'blocked';
  let end = () => {};
  const answer = node.api.permissions.ask(body, { onClose: (fn) => { end = fn; }, waitMs: 43_260_000 });
  return { answer, hangUp: () => end() };
}
const asks = async (node, session, { phone = false, dialogs = true } = {}) => {
  const from = phone ? node.phone : node;
  const got = await from.request(`${API}permissions?session=${session}`, { headers: dialogs ? DIALOGS : {} });
  assert.equal(got.status, 200, got.raw);
  return got.json;
};
const one = async (node, session, options) => (await asks(node, session, options)).asks[0];
const answerFrom = (from, ask, body) => from.post(API + 'permission-answer', { id: ask.id, shown: ask.digest, ...body, ...(ask.machine ? { machine: ask.machine } : {}) });

const node = (t, extra = {}) => fullNode(t, { id: 'mac', label: 'The Mac', tier: 'private', session: C, permissions: true, own: [{ id: C, object: object(C, [turn('hello', 'reply')]), order: 1796637500 }], ...extra });

async function pair(t, { phone = {}, env = {}, sigmaCaps = null } = {}) {
  const caps = shape.CAPS.slice();
  if (sigmaCaps) shape.CAPS.splice(0, shape.CAPS.length, ...sigmaCaps(caps));   // a node that is an older copy says less of itself in its hello
  let sigma;
  try {
    sigma = await fullNode(t, { id: 'sigma', label: 'sigma-1', tier: 'shared', session: A, permissions: true, own: [{ id: A, object: object(A, [turn('hello from sigma', 'reply on sigma')]), order: 1796637600 }] });
  } finally { shape.CAPS.splice(0, shape.CAPS.length, ...caps); }
  const relay = await cuttableLink(t, sigma.lane);
  const mac = await node(t, { phone, env, links: [{ id: 'sigma', label: 'sigma-1', tier: 'shared', kind: 'socket', socket: relay.socket }] });
  await until(() => mac.supervisor.machines()[0].status === 'up', { what: 'sigma to be up' });
  return { sigma, mac, relay };
}
// The Mac's page reads sigma's asks when its own asks for them; the first of them arrives a moment later.
const farAsk = async (mac, session, options) => until(async () => (await asks(mac, session, options)).asks.find((ask) => ask.machine === 'sigma'), { what: 'the far ask' });

test('a client that does not say it shows dialogs is told of permission prompts only, and counts only them', async (t) => {
  const mac = await node(t);
  await asks(mac, C);   // a page is open and looking
  call(mac, payload(C, 'AskUserQuestion', QUESTION));
  call(mac, payload(C, 'ExitPlanMode', PLAN));
  call(mac, payload(C, 'Bash', BASH));
  assert.deepEqual((await asks(mac, C)).asks.map((ask) => ask.kind).sort(), ['permission', 'plan', 'question']);
  assert.deepEqual((await asks(mac, C, { dialogs: false })).asks.map((ask) => ask.tool), ['Bash']);
  assert.equal((await mac.request(API + 'state', { headers: DIALOGS })).json.permissions.open[C], 3);
  assert.equal((await mac.request(API + 'state')).json.permissions.open[C], 1);
  const app = await mac.asApp(`${API}permissions?session=${C}`);   // the Mac app's reader
  assert.deepEqual(app.json.asks.map((ask) => ask.tool), ['Bash']);
});

test('a phone answers a prompt, a question and a plan of this machine, and the hook that asked is told', async (t) => {
  const lines = [];
  const mac = await node(t, { phone: {}, serverLog: (line) => lines.push(line) });
  await asks(mac, C);
  const prompt = call(mac, payload(C, 'Bash', BASH));
  const listed = await asks(mac, C, { phone: true });
  assert.equal(listed.write, true);
  assert.equal((await answerFrom(mac.phone, listed.asks[0], { decision: 'allow' })).status, 200);
  assert.deepEqual(await prompt.answer, { decision: 'allow' });

  const asked = call(mac, payload(C, 'AskUserQuestion', QUESTION));
  const question = await one(mac, C, { phone: true });
  const answered = await answerFrom(mac.phone, question, { decision: 'answer', answers: [{ picks: [1] }] });
  assert.equal(answered.status, 200, answered.raw);
  assert.equal(answered.json.ask.state, 'answered');
  assert.equal(answered.json.ask.by, 'phone');
  assert.deepEqual(await asked.answer, { decision: 'allow', updatedInput: { ...QUESTION, answers: { 'Which place?': 'Lake' } } });

  const planned = call(mac, payload(C, 'ExitPlanMode', PLAN, { permission_mode: 'plan' }));
  const plan = (await asks(mac, C, { phone: true })).asks.find((ask) => ask.state === 'open');
  assert.equal((await answerFrom(mac.phone, plan, { decision: 'approve' })).status, 200);
  assert.deepEqual(await planned.answer, { decision: 'allow', updatedInput: PLAN, mode: 'default' });

  const said = lines.filter((line) => line.includes('permission answer from the phone'));
  assert.equal(said.length, 3);
  assert.ok(said.every((line) => /permission answer from the phone: p[0-9a-f]{12} (?:allow|answer|approve)$/.test(line)), said.join('\n'));
  assert.ok(!lines.join('\n').includes('probe.txt') && !lines.join('\n').includes('Which place'), 'never what was asked');
});

test('the passcode typed over 15 minutes ago is asked again for anything that lets the agent go on, and not for a bare deny', async (t) => {
  const mac = await node(t, { phone: {} });
  await asks(mac, C);
  const prompt = call(mac, payload(C, 'Bash', BASH));
  const asked = call(mac, payload(C, 'AskUserQuestion', QUESTION));
  const planned = call(mac, payload(C, 'ExitPlanMode', PLAN));
  const all = (await asks(mac, C, { phone: true })).asks;
  const of = (kind) => all.find((ask) => ask.kind === kind);
  mac.phone.authAge = STEP_UP + 1;
  for (const [kind, body] of [['permission', { decision: 'allow' }], ['question', { decision: 'answer', answers: [{ picks: [0] }] }], ['plan', { decision: 'approve' }], ['plan', { decision: 'deny', note: 'Do something else.' }]]) {
    const refused = await answerFrom(mac.phone, of(kind), body);
    assert.equal(refused.status, 401, `${kind} ${body.decision}: ${refused.raw}`);
    assert.equal(refused.json.code, 'step_up_required');
  }
  assert.ok((await asks(mac, C)).asks.every((ask) => ask.state === 'open'), 'and nothing was answered');
  for (const kind of ['permission', 'question', 'plan']) assert.equal((await answerFrom(mac.phone, of(kind), { decision: 'deny' })).status, 200, kind);
  for (const held of [prompt, asked, planned]) assert.equal((await held.answer).decision, 'deny');
});

test('a phone set to read only sees the asks and answers none, and an ask is not held for it', async (t) => {
  const mac = await node(t, { phone: { passcode: true }, env: { CONN_READER_PHONE_READONLY: '1' } });
  assert.equal((await call(mac, payload(C, 'Bash', BASH)).answer).why, 'nobody is looking');
  await asks(mac, C);
  call(mac, payload(C, 'Bash', BASH));
  const listed = await asks(mac, C, { phone: true });
  assert.equal(listed.write, false);
  const refused = await answerFrom(mac.phone, listed.asks[0], { decision: 'deny' });
  assert.equal(refused.status, 403);
  assert.equal(refused.json.code, 'phone_read_only');
  assert.equal((await one(mac, C)).state, 'open');
});

test('with a phone address and a passcode an ask is taken with no page open; with no passcode it is not', async (t) => {
  const without = await node(t, { phone: {} });
  assert.equal((await call(without, payload(C, 'Bash', BASH)).answer).why, 'nobody is looking');
  const mac = await node(t, { phone: { passcode: true } });
  const held = call(mac, payload(C, 'Bash', BASH));
  assert.equal(mac.api.permissions.list(C, { touch: false }).asks[0].state, 'open');
  held.hangUp();
  assert.equal((await held.answer).decision, 'none');
});

test('the hook\'s own route is on no phone address, and an answer takes no other field', async (t) => {
  const mac = await node(t, { phone: {} });
  await asks(mac, C);
  assert.equal((await mac.phone.post(API + 'permission-ask', payload(C, 'Bash', BASH))).status, 403);
  call(mac, payload(C, 'Bash', BASH));
  const ask = await one(mac, C);
  for (const extra of [{ by: 'phone' }, { always: true }, { updatedInput: { command: 'rm -rf /' } }, { updatedPermissions: [] }]) {
    const refused = await answerFrom(mac.phone, ask, { decision: 'allow', ...extra });
    assert.equal(refused.status, 400, JSON.stringify(extra));
  }
  const wrong = await answerFrom(mac.phone, ask, { decision: 'approve' });
  assert.equal(wrong.json.code, 'bad_answer', wrong.raw);
  assert.equal((await one(mac, C)).state, 'open');
});

test('a dialog the pane shows while Herdr calls it idle can be answered; with no dialog on the screen it cannot', async (t) => {
  const mac = await node(t);
  await asks(mac, C);
  const asked = call(mac, payload(C, 'AskUserQuestion', QUESTION));
  const ask = await one(mac, C);
  mac.herdr.status = 'idle';
  const gone = await answerFrom(mac, ask, { decision: 'answer', answers: [{ picks: [0] }] });
  assert.equal(gone.json.code, 'moved_on', gone.raw);
  mac.herdr.screen = 'Which place?\n\n❯ 1. Hill\n  2. Lake\n\nEnter to select · ↑/↓ to navigate · Esc to cancel\n';
  const done = await answerFrom(mac, ask, { decision: 'answer', answers: [{ picks: [0] }] });
  assert.equal(done.status, 200, done.raw);
  assert.equal((await asked.answer).updatedInput.answers['Which place?'], 'Hill');
});

test('a helper agent\'s ask is followed in the helper\'s own log', async (t) => {
  const mac = await node(t, { log: true });
  await asks(mac, C);
  const held = call(mac, payload(C, 'Bash', BASH, { agent_id: 'a1b2c3', agent_type: 'general-purpose' }));
  const file = path.join(mac.base, 'projects', '-home-lab', C, 'subagents', 'agent-a1b2c3.jsonl');
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, JSON.stringify({ type: 'assistant', message: { content: [{ type: 'tool_use', id: 't1', name: 'Bash', input: BASH }] } }) + '\n');
  await mac.api.permissions.sweep();
  assert.equal((await one(mac, C)).state, 'open');
  fs.appendFileSync(file, JSON.stringify({ type: 'user', message: { content: [{ type: 'tool_result', tool_use_id: 't1', content: 'ran in the pane' }] } }) + '\n');
  await mac.api.permissions.sweep();
  assert.equal((await one(mac, C)).state, 'elsewhere');
  assert.equal((await held.answer).decision, 'none');
});

test('a phone\'s answer reads as taken only when the session\'s own log shows the call ended that way', async (t) => {
  const mac = await node(t, { phone: {}, log: true });
  await asks(mac, C);
  const file = path.join(mac.base, 'projects', '-home-lab', C + '.jsonl');
  const line = (value) => fs.appendFileSync(file, JSON.stringify(value) + '\n');
  const taken = async (id, result, record = {}) => {
    line({ type: 'assistant', message: { content: [{ type: 'tool_use', id, name: 'AskUserQuestion', input: QUESTION }] } });
    const asked = call(mac, payload(C, 'AskUserQuestion', QUESTION));
    const ask = (await asks(mac, C, { phone: true })).asks.find((each) => each.state === 'open');
    assert.equal((await answerFrom(mac.phone, ask, { decision: 'answer', answers: [{ picks: [1] }] })).status, 200);
    await asked.answer;
    line({ type: 'user', ...record, message: { content: [{ type: 'tool_result', tool_use_id: id, ...result }] } });
    await mac.api.permissions.sweep();
    return (await asks(mac, C)).asks.find((each) => each.id === ask.id).taken;
  };
  assert.equal(await taken('t1', { content: 'answered' }, { toolUseResult: { answers: { 'Which place?': 'Lake' } } }), true);
  assert.equal(await taken('t2', { content: 'rejected', is_error: true }), false, 'Esc in the terminal');
  assert.equal(await taken('t3', { content: 'answered' }, { toolUseResult: { answers: { 'Which place?': 'Hill' } } }), false, 'another choice in the terminal');
});

test('a plan asked again after a stopped run is followed by the new call, not the dead one', async (t) => {
  const mac = await node(t, { phone: {}, log: true });
  await asks(mac, C);
  const file = path.join(mac.base, 'projects', '-home-lab', C + '.jsonl');
  const line = (value) => fs.appendFileSync(file, JSON.stringify(value) + '\n');
  const planCall = (id) => line({ type: 'assistant', message: { content: [{ type: 'tool_use', id, name: 'ExitPlanMode', input: {} }] } });
  planCall('dead');
  line({ type: 'user', message: { content: 'carry on' } });
  planCall('new');
  const asked = call(mac, payload(C, 'ExitPlanMode', PLAN, { permission_mode: 'plan' }));
  const ask = await one(mac, C, { phone: true });
  assert.equal((await answerFrom(mac.phone, ask, { decision: 'approve' })).status, 200);
  await asked.answer;
  line({ type: 'user', message: { content: [{ type: 'tool_result', tool_use_id: 'new', content: 'approved' }] } });
  await mac.api.permissions.sweep();
  assert.equal((await one(mac, C)).taken, true);
});

test('a plan refused at the pane before the ask was tied to its call ends the ask, though the log holds no input for it', async (t) => {
  const mac = await node(t, { log: true });
  await asks(mac, C);
  const file = path.join(mac.base, 'projects', '-home-lab', C + '.jsonl');
  const line = (value) => fs.appendFileSync(file, JSON.stringify({ timestamp: new Date().toISOString(), ...value }) + '\n');
  const asked = call(mac, payload(C, 'ExitPlanMode', PLAN, { permission_mode: 'plan' }));
  line({ type: 'assistant', message: { content: [{ type: 'tool_use', id: 'p1', name: 'ExitPlanMode', input: {} }] } });
  line({ type: 'user', message: { content: [{ type: 'tool_result', tool_use_id: 'p1', content: 'rejected', is_error: true }] } });
  line({ type: 'user', message: { content: [{ type: 'text', text: '[Request interrupted by user for tool use]' }] } });
  await mac.api.permissions.sweep();
  assert.equal((await one(mac, C)).state, 'elsewhere');
  assert.equal((await asked.answer).decision, 'none');
});

test('a revised plan the log does not hold yet is not ended by the refused plan before it', async (t) => {
  const mac = await node(t, { phone: {}, log: true });
  await asks(mac, C);
  const file = path.join(mac.base, 'projects', '-home-lab', C + '.jsonl');
  const line = (value, at = Date.now()) => fs.appendFileSync(file, JSON.stringify({ timestamp: new Date(at).toISOString(), ...value }) + '\n');
  const planCall = (id) => ({ type: 'assistant', message: { content: [{ type: 'tool_use', id, name: 'ExitPlanMode', input: {} }] } });
  const result = (id, extra) => ({ type: 'user', message: { content: [{ type: 'tool_result', tool_use_id: id, ...extra }] } });
  line(planCall('a'), Date.now() - 60_000);
  line(result('a', { content: 'Add a test.', is_error: true }), Date.now() - 50_000);
  const asked = call(mac, payload(C, 'ExitPlanMode', PLAN, { permission_mode: 'plan' }));
  await mac.api.permissions.sweep();
  const ask = await one(mac, C, { phone: true });
  assert.equal(ask.state, 'open');
  assert.equal((await answerFrom(mac.phone, ask, { decision: 'approve' })).status, 200);
  assert.equal((await asked.answer).decision, 'allow');
  line(planCall('b'));
  line(result('b', { content: 'approved' }));
  await mac.api.permissions.sweep();
  assert.equal((await one(mac, C)).taken, true);
});

test('a live pane\'s session that is not on the list is put on it when it asks', async (t) => {
  const mac = await node(t, { phone: { passcode: true } });
  const ran = [];
  mac.herdr.reader = async (args) => { ran.push(args.join(' ')); return { code: 0, stdout: '', stderr: '', timedOut: false, truncated: false }; };
  const log = path.join(mac.base, 'projects', '-home-lab', D + '.jsonl');
  fs.mkdirSync(path.dirname(log), { recursive: true });
  fs.writeFileSync(log, '{}\n');
  mac.herdr.sessionId = D;
  const held = call(mac, payload(D, 'Bash', BASH));
  await until(() => mac.api.permissions.list(D, { touch: false }).asks.length, { what: 'the ask to be taken' });
  await until(() => ran.includes('adopt ' + D), { what: 'the reader to be asked to list it' });
  held.hangUp();
  await held.answer;
  // no pane runs this one: it is left alone
  assert.equal((await call(mac, payload('eeeeeeee-5555-4555-8555-555555555555', 'Bash', BASH)).answer).why, 'not listed');
});

test('a session the owner closed is not put back on the list for an ask, which stays at the pane', async (t) => {
  const mac = await node(t, { phone: { passcode: true } });
  const ran = [];
  mac.herdr.reader = async (args) => { ran.push(args.join(' ')); return { code: 0, stdout: '', stderr: '', timedOut: false, truncated: false }; };
  const log = path.join(mac.base, 'projects', '-home-lab', D + '.jsonl');
  fs.mkdirSync(path.dirname(log), { recursive: true });
  fs.writeFileSync(log, '{}\n');
  mac.herdr.sessionId = D;
  fs.writeFileSync(path.join(mac.outDir, 'closed.txt'), D + '\n');
  assert.equal((await call(mac, payload(D, 'Bash', BASH)).answer).why, 'not listed');
  assert.equal(ran.includes('adopt ' + D), false);
});

test('a question and a plan of another machine are answered from the Mac\'s page and its phone, on that machine', async (t) => {
  const { sigma, mac } = await pair(t);
  await asks(sigma, A);
  const asked = call(sigma, payload(A, 'AskUserQuestion', QUESTION));
  const far = await farAsk(mac, A);
  assert.equal(far.kind, 'question');
  assert.ok(!far.partial);
  assert.equal((await asks(mac, A, { dialogs: false })).asks.length, 0, 'the Mac app\'s reader is not given it');
  const done = await answerFrom(mac.phone, far, { decision: 'answer', answers: [{ other: 'The river' }] });
  assert.equal(done.status, 200, done.raw);
  assert.equal(done.json.ask.state, 'answered');
  assert.equal(done.json.ask.by, 'phone');
  assert.equal(done.json.ask.machine, 'sigma');
  assert.equal((await asked.answer).updatedInput.answers['Which place?'], 'The river');
  assert.equal(sigma.api.permissions.list(A, { touch: false }).asks[0].by, 'phone');

  const planned = call(sigma, payload(A, 'ExitPlanMode', PLAN, { permission_mode: 'plan' }));
  const plan = await until(async () => (await asks(mac, A)).asks.find((ask) => ask.kind === 'plan' && ask.state === 'open'), { what: 'the plan' });
  assert.equal((await answerFrom(mac, plan, { decision: 'deny', note: 'Add a test.' })).status, 200);
  assert.deepEqual(await planned.answer, { decision: 'deny', message: 'Add a test.', interrupt: false });
  assert.equal(sigma.api.permissions.list(A, { touch: false }).asks.find((ask) => ask.kind === 'plan').by, 'computer');
});

test('the passcode rule holds for another machine\'s ask too, before anything is sent there', async (t) => {
  const { sigma, mac, relay } = await pair(t);
  await asks(sigma, A);
  call(sigma, payload(A, 'Bash', BASH));
  const far = await farAsk(mac, A);
  mac.phone.authAge = STEP_UP + 1;
  const refused = await answerFrom(mac.phone, far, { decision: 'allow' });
  assert.equal(refused.json.code, 'step_up_required', refused.raw);
  assert.deepEqual(relay.delivered, []);
  assert.equal((await answerFrom(mac.phone, far, { decision: 'deny' })).status, 200);
});

test('four questions of four options with their previews cross the link whole; a cut one is not answered from here', async (t) => {
  const { sigma, mac } = await pair(t);
  await asks(sigma, A);
  const option = (i) => ({ label: 'Option ' + i, description: 'd'.repeat(300), preview: '```\n' + 'p'.repeat(2000) + '\n```' });
  const big = { questions: [1, 2, 3, 4].map((n) => ({ question: `Question ${n}?`, header: 'H' + n, multiSelect: n % 2 === 0, options: [1, 2, 3, 4].map(option) })) };
  call(sigma, payload(A, 'AskUserQuestion', big));
  const whole = await farAsk(mac, A);
  assert.ok(!whole.partial);
  assert.deepEqual(whole.input, big);
  assert.equal((await answerFrom(mac, whole, { decision: 'deny' })).status, 200);
  call(sigma, payload(A, 'AskUserQuestion', { questions: [{ question: 'Deep?', options: [{ label: 'A', more: { a: { b: { c: 1 } } } }] }] }));
  const cut = await until(async () => (await asks(mac, A)).asks.find((ask) => ask.state === 'open' && ask.input.questions[0].question === 'Deep?'), { what: 'the cut ask' });
  assert.equal(cut.partial, true);
  const refused = await answerFrom(mac, cut, { decision: 'answer', answers: [{ picks: [0] }] });
  assert.equal(refused.json.code, 'not_whole', refused.raw);
  assert.equal((await answerFrom(mac, cut, { decision: 'deny' })).status, 200);
});

test('an older node has no questions to give, and its prompts are answered as before', async (t) => {
  const { sigma, mac } = await pair(t, { sigmaCaps: (caps) => caps.filter((cap) => cap !== 'dialogs') });
  await asks(sigma, A);
  const prompt = call(sigma, payload(A, 'Bash', BASH));
  call(sigma, payload(A, 'AskUserQuestion', QUESTION));
  const far = await farAsk(mac, A);
  assert.equal(far.tool, 'Bash');
  assert.equal((await asks(mac, A)).asks.length, 1);
  const done = await answerFrom(mac.phone, far, { decision: 'allow' });
  assert.equal(done.status, 200, done.raw);
  assert.deepEqual(await prompt.answer, { decision: 'allow' });
});
