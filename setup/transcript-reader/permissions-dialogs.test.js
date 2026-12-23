'use strict';

// node --test setup/transcript-reader/permissions-dialogs.test.js
// The broker (permissions.js) with the two dialogs that are not a permission prompt, the long hold, the checks that keep an ask true and the watch
// that says whether an answer was taken; and the log check's way of following one call (permlog.js). No server, no socket and no hook file
// (permissions.test.js has the routes and the hook command): the only files are records of made-up asks and made-up session logs in a temporary folder.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const permissionsLib = require('./permissions');
const permlog = require('./permlog');

const A = 'aaaaaaaa-1111-4111-8111-111111111111';
const C = 'cccccccc-3333-4333-8333-333333333333';
const START = 1_800_000_000_000;

const payload = (overrides = {}) => ({
  session_id: A, cwd: '/work/alpha', permission_mode: 'default', hook_event_name: 'PermissionRequest',
  tool_name: 'Bash', tool_input: { command: 'touch probe.txt' }, ...overrides,
});
const QUESTION = { questions: [{ question: 'Which place?', header: 'Place', multiSelect: false, options: [{ label: 'Hill' }, { label: 'Lake' }] }] };
const question = (overrides = {}) => payload({ tool_name: 'AskUserQuestion', tool_input: QUESTION, ...overrides });
const PLAN = { plan: '## Steps\n1. Write it.', planFilePath: '/work/plan.md' };
const plan = () => payload({ tool_name: 'ExitPlanMode', tool_input: PLAN, permission_mode: 'plan' });

function broker(extra = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'reader-dialogs-'));
  let clock = START;
  const status = { value: 'blocked', reads: 0 };
  const log = { value: 'pending', ending: { failed: false, answers: null } };   // how the call ended, once value is 'done'
  const file = path.join(dir, 'asks.json');
  const options = {
    now: () => clock, enabled: true, file, hookFile: null, listed: () => [A], needPage: false, sweepMs: 0,
    paneStatus: async () => { status.reads += 1; return status.value; }, logState: async () => log.value, logEnding: async () => (log.value === 'done' ? log.ending : null), ...extra,
  };
  const perms = permissionsLib.create(options);
  const call = (body = payload(), connection = {}) => {
    let end = () => {};
    const answer = perms.ask(body, { onClose: (fn) => { end = fn; }, ...connection });
    return { answer, hangUp: () => end() };
  };
  return { perms, call, status, log, file, options, tick: (ms) => { clock += ms; } };
}
const first = (b) => b.perms.list(A).asks[0];
const answer = (b, body, from) => { const ask = first(b); return b.perms.answer({ id: ask.id, shown: ask.digest, ...body }, from); };
const pendingStill = async (promise) => Promise.race([promise.then(() => false), new Promise((resolve) => setTimeout(() => resolve(true), 20))]);

test('a question is taken with its kind, answered with picks, and the hook gets the ask\'s own input with the answers', async () => {
  const b = broker();
  const call = b.call(question());
  assert.equal(first(b).kind, 'question');
  assert.equal(first(b).state, 'open');
  const done = await answer(b, { decision: 'answer', answers: [{ picks: [1] }] });
  assert.equal(done.state, 'answered');
  assert.equal(done.by, 'computer');
  assert.equal(done.taken, null, 'sent, and not yet seen to be taken');
  assert.deepEqual(await call.answer, { decision: 'allow', updatedInput: { ...QUESTION, answers: { 'Which place?': 'Lake' } } });
});

test('a sent answer reads as taken only when the session log shows the call\'s result, and as not taken when it never does', async () => {
  const b = broker();
  b.call(question());
  await answer(b, { decision: 'answer', answers: [{ picks: [0] }] }, { by: 'phone' });
  assert.equal(first(b).by, 'phone');
  await b.perms.sweep();
  assert.equal(first(b).taken, null, 'no result yet: nothing is claimed');
  b.log.value = 'done';
  const before = b.perms.rev();
  await b.perms.sweep();
  assert.equal(first(b).taken, true);
  assert.ok(b.perms.rev() > before, 'the page is told');
  const lost = broker();
  lost.call(plan());
  await answer(lost, { decision: 'approve' });
  lost.tick(permissionsLib.TAKEN_WATCH_MS - 1000);
  await lost.perms.sweep();
  assert.equal(first(lost).taken, null);
  lost.tick(2000);
  await lost.perms.sweep();
  assert.equal(first(lost).taken, false);
});

test('a result is not proof by itself: the terminal makes one too, so it counts only when the call ended the way the sent answer would end it', async () => {
  const lake = { 'Which place?': 'Lake' };
  const after = async (body, sent, ending) => {
    const b = broker();
    b.call(body);
    await answer(b, sent);
    b.log.value = 'done';
    b.log.ending = ending;
    await b.perms.sweep();
    return first(b).taken;
  };
  const picked = { decision: 'answer', answers: [{ picks: [1] }] };
  assert.equal(await after(question(), picked, { failed: false, answers: lake }), true);
  assert.equal(await after(question(), picked, { failed: false, answers: null }), true, 'a log that holds no answers: the result alone');
  assert.equal(await after(question(), picked, { failed: false, answers: { 'Which place?': 'Hill' } }), false, 'another choice, made in the terminal');
  assert.equal(await after(question(), picked, { failed: true, answers: null }), false, 'Esc in the terminal');
  assert.equal(await after(plan(), { decision: 'approve' }, { failed: true, answers: null }), false, 'kept in planning in the terminal');
  assert.equal(await after(plan(), { decision: 'deny' }, { failed: true, answers: null }), true, 'a refusal ends the call as an error');
  assert.equal(await after(plan(), { decision: 'deny' }, { failed: false, answers: null }), false, 'approved in the terminal instead');
  assert.equal(await after(question(), { decision: 'deny' }, { failed: false, answers: lake }), false, 'answered in the terminal instead');
  const noted = { decision: 'deny', note: 'Add a test.' };
  assert.equal(await after(plan(), noted, { failed: true, answers: null, text: 'Add a test.' }), true, 'Claude Code writes the refusal\'s words as the result');
  assert.equal(await after(plan(), noted, { failed: true, answers: null, text: 'The user doesn\'t want to proceed with this tool use.' }), false, 'refused in the terminal: the note never arrived');
  assert.equal(await after(plan(), { decision: 'deny', note: 'proceed' }, { failed: true, answers: null, text: 'The user doesn\'t want to proceed with this tool use.' }), false, 'a short note that is a word of the terminal\'s sentence');
});

test('log check: how a call ended is read with its error flag and, for a question, the answers it got', () => {
  const file = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'reader-permlog-ending-')), A + '.jsonl');
  const use = (id, name, input) => JSON.stringify({ type: 'assistant', message: { content: [{ type: 'tool_use', id, name, input }] } });
  const result = (id, extra = {}, record = {}) => JSON.stringify({ type: 'user', ...record, message: { content: [{ type: 'tool_result', tool_use_id: id, content: 'x', ...extra }] } });
  const answers = { 'Which place?': 'Lake' };
  fs.writeFileSync(file, [use('q', 'AskUserQuestion', QUESTION), result('q', {}, { toolUseResult: { questions: [], answers } }), result('q'), use('p', 'ExitPlanMode', {}), result('p', { is_error: true, content: 'keep planning' }, { toolUseResult: 'Error: keep planning' }), use('r', 'Read', {}), result('r', { is_error: true, content: [{ type: 'text', text: 'first' }, { type: 'text', text: 'second' }] }), use('w', 'Bash', { command: 'ls' })].join('\n') + '\n');
  const check = permlog.create();
  assert.deepEqual(check.ending(file, { id: 'q', tool: 'AskUserQuestion', input: QUESTION }), { failed: false, answers, text: '' }, 'a later copy of the result without the answers does not lose them');
  assert.deepEqual(check.ending(file, { id: 'p', tool: 'ExitPlanMode', input: PLAN }), { failed: true, answers: null, text: 'keep planning' });
  assert.equal(check.ending(file, { id: 'r', tool: 'Read', input: {} }).text, 'first\nsecond');
  assert.deepEqual(check.ending(file, { tool: 'ExitPlanMode', input: PLAN, byName: true }), { failed: true, answers: null, text: 'keep planning' }, 'a call that was never bound is found by what it asked');
  assert.equal(check.ending(file, { id: 'w', tool: 'Bash', input: { command: 'ls' } }), null, 'still waiting');
  assert.equal(check.ending(null, { id: 'q', tool: 'AskUserQuestion', input: QUESTION }), null);
});

test('a permission prompt is not watched: allow is the whole answer', async () => {
  const b = broker();
  const call = b.call();
  const done = await answer(b, { decision: 'allow' });
  assert.equal(done.taken, null);
  assert.deepEqual(await call.answer, { decision: 'allow' });
  b.tick(permissionsLib.TAKEN_WATCH_MS * 2);
  await b.perms.sweep();
  assert.equal(first(b).taken, null);
});

test('a plan is approved with its input back and the session asking before each edit; a note keeps it in planning', async () => {
  const b = broker();
  const call = b.call(plan());
  assert.equal(first(b).kind, 'plan');
  assert.equal((await answer(b, { decision: 'approve' })).state, 'approved');
  assert.deepEqual(await call.answer, { decision: 'allow', updatedInput: PLAN, mode: 'default' });
  const again = broker();
  const second = again.call(plan());
  const kept = await answer(again, { decision: 'deny', note: 'Add a test first.' });
  assert.equal(kept.state, 'denied');
  assert.deepEqual(await second.answer, { decision: 'deny', message: 'Add a test first.', interrupt: false });
});

test('a word of the wrong kind is refused and the ask stays open', async () => {
  const b = broker();
  const call = b.call(question());
  for (const body of [{ decision: 'allow' }, { decision: 'approve' }, { decision: 'answer', answers: [] }, { decision: 'answer', answers: [{ picks: [5] }] }, { decision: 'deny', note: 'x' }]) {
    await assert.rejects(answer(b, body), (error) => error.status === 400, JSON.stringify(body));
  }
  assert.equal(first(b).state, 'open');
  assert.ok(await pendingStill(call.answer));
  b.perms.close();
});

test('a question or a plan no card could show whole is left to the pane', async () => {
  const b = broker();
  for (const body of [question({ tool_input: { questions: [] } }), question({ tool_input: { questions: [{ question: 'Q?', options: [] }] } }), payload({ tool_name: 'ExitPlanMode', tool_input: {} }), payload({ tool_name: 'ExitPlanMode', tool_input: { plan: '' } })]) {
    assert.equal((await b.call(body).answer).decision, 'none');
  }
  assert.equal(b.perms.list().asks.length, 0);
});

test('where someone can answer from elsewhere, an ask is taken with no page open and held long, never longer than the hook waits', async () => {
  const b = broker({ needPage: true, holdAway: () => true, awayMs: 3_600_000 });
  const call = b.call(payload(), { waitMs: 3_700_000 });
  assert.equal(first(b).state, 'open', 'nobody is looking, and it is taken');
  b.tick(3_599_000);
  await b.perms.sweep();
  assert.equal(first(b).state, 'open');
  b.tick(2000);
  await b.perms.sweep();
  assert.equal(first(b).state, 'expired');
  assert.equal((await call.answer).decision, 'none');
  // a hook that does not say how long it waits is one that waits the old 630 s
  const old = broker({ needPage: true, holdAway: () => true, awayMs: 3_600_000 });
  old.call();
  old.tick(624_000);
  await old.perms.sweep();
  assert.equal(first(old).state, 'open');
  old.tick(2000);
  await old.perms.sweep();
  assert.equal(first(old).state, 'expired', 'it expires here before the hook gives up, so it does not read as answered in the pane');
});

test('without that, the rule is as it was: a page open and looking, and ten minutes', async () => {
  const b = broker({ needPage: true });
  assert.equal((await b.call().answer).why, 'nobody is looking');
  b.perms.list(A);
  b.call(payload(), { waitMs: 43_200_000 });
  b.tick(599_000);
  b.perms.list(A);
  await b.perms.sweep();
  assert.equal(first(b).state, 'open');
  b.tick(2000);
  await b.perms.sweep();
  assert.equal(first(b).state, 'expired');
});

test('one reading without a dialog is not the end of an ask; two in a row are', async () => {
  const b = broker();
  const call = b.call();
  await b.perms.sweep();
  b.status.value = 'idle';
  await b.perms.sweep();
  assert.equal(first(b).state, 'open', 'one reading can fall on a redraw');
  b.status.value = 'blocked';
  await b.perms.sweep();
  b.status.value = 'idle';
  await b.perms.sweep();
  assert.equal(first(b).state, 'open', 'and the count starts again');
  await b.perms.sweep();
  assert.equal(first(b).state, 'elsewhere');
  assert.equal((await call.answer).decision, 'none');
});

test('two checks asked for at once are one: a reading is not counted twice', async () => {
  let release;
  let gate = null;
  const b = broker({ paneStatus: async () => { if (gate) await gate; return b.status.value; } });
  b.call();
  await b.perms.sweep();
  b.status.value = 'idle';
  gate = new Promise((resolve) => { release = resolve; });
  const both = [b.perms.sweep(), b.perms.sweep()];
  release();
  await Promise.all(both);
  assert.equal(first(b).state, 'open');
  b.perms.close();
});

test('an ask seen on screen with nobody looking is checked every 15 s, and at once again when a page looks', async () => {
  const b = broker({ needPage: true, holdAway: () => true });
  b.call(payload(), { waitMs: 43_200_000 });
  await b.perms.sweep();
  const reads = b.status.reads;
  b.tick(1500);
  await b.perms.sweep();
  assert.equal(b.status.reads, reads, 'not yet');
  b.tick(permissionsLib.SEEN_SWEEP_MS);
  await b.perms.sweep();
  assert.equal(b.status.reads, reads + 1);
  b.perms.list(A);
  await b.perms.sweep();
  assert.equal(b.status.reads, reads + 2, 'a page looks: checked at every sweep');
  b.perms.close();
});

test('a session that is not listed is taken when it can be put on the list, and left alone when it cannot', async () => {
  const asked = [];
  const b = broker({ adopt: async (session) => { asked.push(session); return session === C; } });
  const taken = b.call(payload({ session_id: C }));
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal(b.perms.list(C).asks[0].state, 'open');
  assert.deepEqual(asked, [C]);
  taken.hangUp();
  await taken.answer;
  const other = 'dddddddd-4444-4444-8444-444444444444';
  assert.equal((await b.call(payload({ session_id: other })).answer).why, 'not listed');
  const failing = broker({ adopt: async () => { throw new Error('no reader'); } });
  assert.equal((await failing.call(payload({ session_id: C })).answer).why, 'not listed');
});

test('a hook that ends while its session is being listed leaves no ask behind', async () => {
  let release;
  const gate = new Promise((resolve) => { release = resolve; });
  const b = broker({ adopt: () => gate.then(() => true) });
  const call = b.call(payload({ session_id: C }));
  call.hangUp();
  release();
  assert.equal((await call.answer).why, 'ended');
  assert.equal(b.perms.list().asks.length, 0);
});

test('one ask takes one answer: a second one is refused and the hook keeps the first', async () => {
  const b = broker();
  const call = b.call(question());
  const ask = first(b);
  await answer(b, { decision: 'answer', answers: [{ picks: [0] }] });
  await assert.rejects(b.perms.answer({ id: ask.id, shown: ask.digest, decision: 'deny' }), (error) => error.code === 'over' && error.status === 409);
  assert.equal((await call.answer).updatedInput.answers['Which place?'], 'Hill');
});

test('a helper running behind the scenes shows no dialog while its hook waits, so its ask is soon let go and the pane asks', async () => {
  const b = broker({ holdAway: () => true });
  b.status.value = 'working';
  const call = b.call(payload({ agent_id: 'abc123' }), { waitMs: 43_260_000 });
  b.tick(permissionsLib.SEEN_GRACE_MS - 500);
  await b.perms.sweep();
  assert.equal(first(b).state, 'open');
  b.tick(1000);
  await b.perms.sweep();
  assert.equal(first(b).state, 'expired', 'held long for someone away, and still let go');
  assert.equal((await call.answer).decision, 'none');
});

test('switched off, nothing is taken or answered, and what was held is let go', async () => {
  let on = true;
  const b = broker({ stillOn: () => on });
  const call = b.call();
  const ask = first(b);
  on = false;
  await assert.rejects(b.perms.answer({ id: ask.id, shown: ask.digest, decision: 'allow' }), (error) => error.code === 'off');
  assert.equal((await b.call().answer).why, 'off');
  await b.perms.sweep();
  assert.equal(first(b).state, 'gone');
  assert.equal((await call.answer).decision, 'none');
});

test('an ask still waiting is never dropped by newer ones, and the list puts it first', async () => {
  const b = broker();
  const held = b.call(payload({ tool_input: { command: 'the first' } }));
  const id = first(b).id;
  for (let i = 0; i < permissionsLib.MAX_RECORDS + 20; i++) {
    b.tick(1000);
    const other = b.call(payload({ tool_input: { command: 'n' + i } }));
    other.hangUp();
    await other.answer;
  }
  const asks = b.perms.list(A).asks;
  assert.equal(asks[0].id, id);
  assert.equal(asks[0].state, 'open');
  assert.equal(JSON.parse(fs.readFileSync(b.file, 'utf8')).records.length, permissionsLib.MAX_RECORDS);
  held.hangUp();
});

test('a big open ask stays in the file however big the file gets', async () => {
  const b = broker();
  const calls = [];
  for (let i = 0; i < 30; i++) calls.push(b.call(payload({ tool_input: { content: i + 'x'.repeat(permissionsLib.MAX_SHOWN_BYTES - 100) } })));
  assert.equal(JSON.parse(fs.readFileSync(b.file, 'utf8')).records.length, 30);
  b.perms.close();
  await Promise.all(calls.map((call) => call.answer));
});

test('after a restart an answer that was still being watched reads as not seen to be taken', async () => {
  const b = broker();
  b.call(question());
  await answer(b, { decision: 'answer', answers: [{ picks: [0] }] });
  const again = permissionsLib.create({ ...b.options });
  assert.equal(again.list(A).asks[0].taken, false);
});

test('an ask follows one call by its id, found when the log holds it', async () => {
  const found = [];
  const b = broker({ findCall: async (record) => { found.push(record.tool); return found.length > 1 ? 'toolu_9' : null; }, logState: async (record) => (record.tool_use_id === 'toolu_9' ? 'done' : 'unknown') });
  const call = b.call();
  await b.perms.sweep();
  assert.equal(first(b).state, 'open', 'not in the log yet');
  await b.perms.sweep();
  assert.equal(first(b).state, 'elsewhere');
  assert.equal((await call.answer).decision, 'none');
});

test('a helper agent\'s id is kept only when it can name a file', async () => {
  const b = broker();
  b.call(payload({ agent_id: 'abc123_x-1' }));
  b.call(payload({ agent_id: '../../etc', tool_input: { command: 'two' } }));
  const kept = JSON.parse(fs.readFileSync(b.file, 'utf8')).records;
  assert.deepEqual(kept.map((record) => record.agent), [null, 'abc123_x-1']);
  b.perms.close();
});

test('log check: the call found is the oldest of equal calls still waiting, after the newest that already has its result', () => {
  const file = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'reader-permlog-find-')), A + '.jsonl');
  const use = (id, input, name = 'Bash') => JSON.stringify({ type: 'assistant', message: { content: [{ type: 'tool_use', id, name, input }] } });
  const result = (id) => JSON.stringify({ type: 'user', message: { content: [{ type: 'tool_result', tool_use_id: id, content: 'x' }] } });
  const write = (...lines) => fs.writeFileSync(file, lines.join('\n') + '\n');
  const check = permlog.create();
  const input = { command: 'ls' };
  assert.equal(check.find(file, 'Bash', input), null, 'no log');
  assert.equal(check.result(file, 'a'), 'unknown');
  write(use('left', input), use('a', input), result('a'), use('b', input), use('c', input), use('d', { command: 'pwd' }));
  assert.equal(check.find(file, 'Bash', input), 'b', 'calls run in order; one left without a result before an answered one is stale');
  assert.equal(check.result(file, 'b'), 'pending');
  write(use('a', input), result('a'));
  assert.equal(check.find(file, 'Bash', input), null, 'the call is not written yet');
  assert.equal(check.result(file, 'a'), 'done');
  // a plan: the log's copy of the input can be empty, so it is found by its name
  write(use('p', {}, 'ExitPlanMode'));
  assert.equal(check.find(file, 'ExitPlanMode', PLAN), null);
  assert.equal(check.find(file, 'ExitPlanMode', PLAN, { byName: true }), 'p');
});

test('log check: a call of an earlier turn, left without a result by a stopped run, is never the one an ask is about', () => {
  const file = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'reader-permlog-turn-')), A + '.jsonl');
  const use = (id, input, name = 'Bash') => JSON.stringify({ type: 'assistant', message: { content: [{ type: 'tool_use', id, name, input }] } });
  const said = (content, extra = {}) => JSON.stringify({ type: 'user', ...extra, message: { content } });
  const write = (...lines) => fs.writeFileSync(file, lines.join('\n') + '\n');
  const check = permlog.create();
  const input = { command: 'ls' };
  for (const prompt of ['go on', [{ type: 'text', text: 'go on' }]]) {
    write(use('dead', input), use('deadplan', {}, 'ExitPlanMode'), said(prompt));
    assert.equal(check.find(file, 'Bash', input), null, 'the new call is not written yet');
    assert.equal(check.find(file, 'ExitPlanMode', PLAN, { byName: true }), null);
    write(use('dead', input), use('deadplan', {}, 'ExitPlanMode'), said(prompt), use('new', input), use('newplan', {}, 'ExitPlanMode'));
    assert.equal(check.find(file, 'Bash', input), 'new');
    assert.equal(check.find(file, 'ExitPlanMode', PLAN, { byName: true }), 'newplan');
  }
  write(use('a', input), said('a note the harness adds', { isMeta: true }), use('b', input));
  assert.equal(check.find(file, 'Bash', input), 'a', 'a line the harness adds starts no turn: parallel calls stay oldest first');
});

test('log check: for a call not tied to an ask, a result written before the ask belongs to an earlier call', () => {
  const file = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'reader-permlog-since-')), A + '.jsonl');
  const at = (ms) => new Date(START + ms).toISOString();
  const use = (id) => JSON.stringify({ type: 'assistant', timestamp: at(0), message: { content: [{ type: 'tool_use', id, name: 'Bash', input: { command: 'ls' } }] } });
  const result = (id, ms) => JSON.stringify({ type: 'user', timestamp: at(ms), message: { content: [{ type: 'tool_result', tool_use_id: id, content: 'x' }] } });
  const write = (...lines) => fs.writeFileSync(file, lines.join('\n') + '\n');
  const check = permlog.create();
  const since = START + 5000;
  const ended = () => check.ending(file, { tool: 'Bash', input: { command: 'ls' }, since });
  const state = () => check.state(file, 'Bash', { command: 'ls' }, { since });
  write(use('a'), result('a', 1000));
  assert.deepEqual([state(), ended()], ['unknown', null], 'the new call is not written yet');
  write(use('a'), result('a', 1000), result('a', 9000));
  assert.deepEqual([state(), ended()], ['unknown', null], 'a later copy of an old result does not make it new');
  write(use('a'), result('a', 1000), use('b'));
  assert.deepEqual([state(), ended()], ['pending', null]);
  write(use('a'), result('a', 1000), use('b'), result('b', 5000));
  assert.deepEqual([state(), ended()], ['done', { failed: false, answers: null, text: '' }]);
});
