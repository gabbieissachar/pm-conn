'use strict';

// Tests for the message bar's session chip: what the session in the box runs - account, model, effort, context, roll-overs (prototype/sessionchip.js, README "The session chip"). Run from the repo root:
//   node --test setup/transcript-reader/sessionchip.test.js
// The module runs in a bare sandbox. The server and two-machine cases run the real api.js on unix sockets under /tmp with a stand-in for Herdr and made-up process records
// (peernode.js): no TCP listener, no real pane, session, home or log.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const vm = require('vm');
const { A, object, until } = require('./peerkit');
const { fullNode } = require('./peernode');
const { create } = require('./api');
const shape = require('./peershape');

const read = (name) => fs.readFileSync(path.join(__dirname, 'prototype', name), 'utf8');
const chip = vm.runInNewContext(read('sessionchip.js') + '\nsessionChip', {});
const plain = (value) => JSON.parse(JSON.stringify(value));

test('account: the name Conn\'s usage list uses - "work" for ~/.claude, else the folder\'s suffix', () => {
  assert.equal(chip.accountName('~/.claude'), 'work');
  assert.equal(chip.accountName('~/.claude-second'), 'second');
  assert.equal(chip.accountName('~/.claude_personal'), 'personal');
  assert.equal(chip.accountName('~/.claude-personal-2'), 'personal 2', 'a dash in the suffix reads as a space, as in Conn');
  assert.equal(chip.accountName('/srv/accounts/.claude-spare'), 'spare', 'a folder outside the home');
  assert.equal(chip.accountName('/srv/accounts/shared'), 'shared', 'a folder with another name is called by it');
  assert.equal(chip.accountName('~/.claude-'), 'account');
  assert.equal(chip.accountName('~/.claude-work'), 'work (.claude-work)', 'a second folder never reads as the default one');
  assert.equal(chip.accountName('~/.claude-' + 'x'.repeat(40)).length, 24);
  assert.equal(chip.accountName(''), '');
});

test('model: the full name of an Opus, Sonnet, Haiku, Fable or Codex id; an unknown id as written', () => {
  const cases = {
    'claude-sonnet-5-5': 'Sonnet 5.5', 'claude-opus-5-5': 'Opus 5.5', 'claude-haiku-5-5': 'Haiku 5.5', 'claude-fable-5-2': 'Fable 5.2',
    'claude-haiku-4-5-20251001': 'Haiku 4.5', 'claude-opus-4-20250514': 'Opus 4', 'claude-sonnet-5': 'Sonnet 5', 'claude-opus-5-5[1m]': 'Opus 5.5',
    'claude-3-5-sonnet-20241022': 'Sonnet 3.5', 'claude-3-opus-latest': 'Opus 3',
    'gpt-5.6-luna': 'GPT-5.6 Luna', 'gpt-6-luna': 'GPT-6 Luna', 'gpt-5.6-terra': 'GPT-5.6 Terra',
    'gpt-5.4-codex': 'gpt-5.4-codex', 'claude-newfamily-9': 'claude-newfamily-9', 'us.anthropic.claude-sonnet-5-5-v1:0': 'us.anthropic.claude-sonnet-5-5-v1:0',
  };
  for (const [id, name] of Object.entries(cases)) assert.equal(chip.modelName(id), name, id);
  assert.equal(chip.modelName(''), '');
});

test('model: the short name the chip shows', () => {
  const cases = {
    'claude-sonnet-5-6': 'sonn5.6', 'claude-opus-5-6': 'opus5.6', 'claude-haiku-5-5': 'haiku5.5', 'claude-fable-5-2': 'fable5.2', 'claude-haiku-4-5-20251001': 'haiku4.5',
    'claude-sonnet-5': 'sonn5', 'claude-opus-5-5[1m]': 'opus5.5', 'claude-3-5-sonnet-20241022': 'sonn3.5',
    'gpt-5.6-luna': 'luna5.6', 'gpt-6-luna': 'luna6', 'gpt-5.6-sol': 'sol5.6', 'gpt-5.6-terra': 'terra5.6',
    'gpt-5.4-codex': 'gpt-5.4-codex', 'gpt-6-luna-fast': 'gpt-6-luna-fast', 'claude-newfamily-9': 'claude-newfamily-9',
  };
  for (const [id, name] of Object.entries(cases)) assert.equal(chip.shortName(id), name, id);
  assert.equal(chip.shortName(''), '');
});

const LOG = { folder: '~/.claude-second', model: 'claude-sonnet-5-5' };
const FULL = { folder: '~/.claude-second', model: 'claude-sonnet-5-6', effort: 'xhigh', tokens: 293_000, percent: 73, rolls: 0, summaries: 1 };
const shown = (said, narrow) => plain(chip.parts(said, narrow));

test('a live pane: the folder of its process wins over the log\'s, and the model is the latest reply\'s', () => {
  const said = chip.view({ runsOn: LOG, folder: '~/.claude', live: true });
  assert.deepEqual(plain(said), { account: 'work', folder: '~/.claude', model: 'Sonnet 5.5', short: 'sonn5.5', modelId: 'claude-sonnet-5-5', effort: '', context: '', contextText: '',
    contextNote: '', rolls: null, summaries: null, dim: false, source: 'From the running process in the pane. The model is the one on its latest reply.' });
  assert.equal(chip.view({ runsOn: LOG, live: true }).source, 'From the session log. The model is the one on its latest reply.', 'a pane that names no process (Codex)');
});

test('no live pane: the last known values, dimmed, and said to be from the log', () => {
  const said = chip.view({ runsOn: LOG, folder: '~/.claude', live: false });
  assert.equal(said.dim, true);
  assert.equal(said.account, 'second', 'a process folder without a running pane is not used');
  assert.equal(said.model, 'Sonnet 5.5');
  assert.equal(said.source, 'Last seen in the session log');
  assert.match(chip.label(said), /Last seen in the session log$/);
});

test('a new session with no reply yet shows the account only, never a guessed model', () => {
  const said = chip.view({ runsOn: { folder: '~/.claude-second' }, folder: '~/.claude-second', live: true });
  assert.equal(said.account, 'second');
  assert.equal(said.model, '');
  assert.equal(said.source, 'From the running process in the pane.', 'nothing is said about a model there is none of');
});

test('nothing known, no chip: a far machine that reports nothing, or an agent whose log names no model', () => {
  assert.equal(chip.view({ far: 'sigma-1', live: true }), null);
  assert.equal(chip.view({ runsOn: {}, live: false }), null);
  assert.equal(chip.view({}), null);
  assert.equal(chip.view({ runsOn: { model: 'gpt-5.4' }, live: true }).account, '', 'a non-Claude agent that names a model shows the model, with no account');
  assert.equal(chip.view({ runsOn: LOG, far: 'sigma-1', live: true }).source, 'As sigma-1 reports it. The model is the one on its latest reply.');
});

test('the row: account, short model, effort, context percentage, roll-overs', () => {
  const said = chip.view({ runsOn: FULL, live: true });
  assert.deepEqual(shown(said, false), { account: 'second', model: 'sonn5.6', more: 'xhigh · 73% · ↻ 0' });
  assert.deepEqual([said.contextText, said.contextNote], ['73% · 293k tokens', "as Claude's status line shows it"], 'no total: no record says what the percentage is of');
  assert.deepEqual([said.rolls, said.summaries], [0, 1]);
  assert.deepEqual(shown(chip.view({ runsOn: { ...FULL, rolls: 3 }, live: true }), false).more, 'xhigh · 73% · ↻ 3');
  assert.equal(said.source, 'From the session log. Model, effort and context are as of its latest reply.');
  assert.equal(chip.label(said), 'Session account second, model Sonnet 5.6, effort xhigh, context 73%, 0 roll-overs. Show details');
});

test('a narrow row shows the model and the context alone, or the account while no model is known', () => {
  const both = chip.view({ runsOn: FULL, live: true });
  assert.deepEqual(shown(both, true), { account: '', model: 'sonn5.6', more: '73%' });
  const fresh = chip.view({ runsOn: { folder: '~/.claude', rolls: 2 }, live: true });
  assert.deepEqual(shown(fresh, true), { account: 'work', model: '', more: '' });
  assert.deepEqual(shown(fresh, false), { account: 'work', model: '', more: '↻ 2' }, 'a successor with no reply yet');
});

test('a Claude percentage is only ever the one its status line gives: without it the token count is shown', () => {
  const bare = chip.view({ runsOn: LOG, live: true });
  assert.deepEqual(shown(bare, false), { account: 'second', model: 'sonn5.5', more: '' }, 'no home supervises it: no roll-over item');
  assert.deepEqual([bare.context, bare.contextText, bare.rolls, bare.summaries], ['', '', null, null]);
  const tokens = chip.view({ runsOn: { ...LOG, tokens: 186_400 }, live: true });
  assert.deepEqual([tokens.context, tokens.contextText, tokens.contextNote], ['186k', '186k tokens', '']);
  assert.deepEqual(shown(tokens, true).more, '186k');
  assert.equal(chip.label(tokens), 'Session account second, model Sonnet 5.5, context 186k tokens. Show details', 'a count is read with its unit');
  const windowed = chip.view({ runsOn: { ...LOG, tokens: 293_000, window: 1_000_000 }, live: true });
  assert.deepEqual([windowed.context, windowed.contextText, windowed.contextNote], ['293k', '293k tokens', ''], 'never tokens over a window for Claude');
  assert.equal(chip.view({ runsOn: { ...LOG, percent: 0, tokens: 900 }, live: true }).context, '0%', 'what the status line says');
  assert.equal(chip.view({ runsOn: { ...LOG, percent: 100 }, live: true }).contextText, '100%');
  for (const [count, text] of [[640, '640'], [1_000, '1k'], [272_000, '272k'], [999_600, '1M'], [1_250_000, '1.3M']]) {
    assert.equal(chip.view({ runsOn: { ...LOG, tokens: count }, live: true }).context, text, String(count));
  }
  const odd = chip.view({ runsOn: { ...LOG, tokens: -1, percent: '7', window: 'big', rolls: -2, summaries: 1.5 }, live: true });
  assert.deepEqual([odd.context, odd.rolls, odd.summaries], ['', null, null]);
});

test('a Codex percentage is the tokens over the window its log records, else the token count', () => {
  const CODEX = { model: 'gpt-5.6-luna', effort: 'high', tokens: 54_400, window: 272_000, summaries: 0 };
  const said = chip.view({ runsOn: CODEX, live: true });
  assert.deepEqual([said.context, said.contextText, said.contextNote], ['20%', '20% · 54k of 272k tokens', 'tokens over the window its log records']);
  assert.deepEqual([shown(said, false).more, shown(said, true).more], ['high · 20%', '20%']);
  assert.equal(chip.label(said), 'Session model GPT-5.6 Luna, effort high, context 20%. Show details');
  assert.equal(chip.view({ runsOn: { ...CODEX, tokens: 272_000 }, live: true }).context, '100%', 'a full window');
  for (const [change, count] of [[{ window: undefined }, '54k'], [{ window: 0 }, '54k'], [{ window: 'big' }, '54k'], [{ tokens: 300_000 }, '300k']]) {
    const bare = chip.view({ runsOn: { ...CODEX, ...change }, live: true });
    assert.deepEqual([bare.context, bare.contextText, bare.contextNote], [count, `${count} tokens`, ''], JSON.stringify(change));
  }
  assert.equal(chip.view({ runsOn: { ...CODEX, tokens: undefined }, live: true }).context, '', 'a window alone says nothing');
});

test('a session no pane runs keeps the last known values', () => {
  const said = chip.view({ runsOn: FULL, live: false });
  assert.equal(said.dim, true);
  assert.deepEqual(shown(said, false).more, 'xhigh · 73% · ↻ 0');
});

// ---------------------------------------------------------------- the server

const record = (folder, pid, sessionId) => {
  fs.mkdirSync(path.join(folder, 'sessions'), { recursive: true });
  fs.writeFileSync(path.join(folder, 'sessions', `${pid}.json`), JSON.stringify({ pid, sessionId }));
};

test('state: the live pane carries the config folder of the process that runs its session', async (t) => {
  const node = await fullNode(t);
  record(node.base, process.pid, A);   // fullNode reads <base>/sessions
  const answer = await node.request('/api/transcript-reader/state');
  assert.equal(answer.status, 200, answer.raw);
  assert.equal(answer.json.panes[A].folder, node.base);
});

test('state: with no process record the pane names no folder', async (t) => {
  const node = await fullNode(t);
  const answer = await node.request('/api/transcript-reader/state');
  assert.equal(answer.status, 200, answer.raw);
  assert.ok(answer.json.panes[A]);
  assert.equal('folder' in answer.json.panes[A], false);
});

// Two config folders under one made-up home, each with a copy of the session's log and a running process: the account switch with the old pane still up.
async function switched(t, { newest }) {
  const { tmp } = require('./peerkit');
  const home = tmp('runs-');
  const folders = ['.claude', '.claude-second'].map((name) => path.join(home, name));
  const logs = folders.map((folder) => path.join(folder, 'projects', '-p', `${A}.jsonl`));
  folders.forEach((folder, i) => {
    fs.mkdirSync(path.dirname(logs[i]), { recursive: true });
    fs.writeFileSync(logs[i], JSON.stringify({ type: 'user', message: { role: 'user', content: `turn of copy ${i}` } }) + '\n');
    fs.utimesSync(logs[i], new Date(2026, 0, 1), new Date(2026, 0, i === newest ? 3 : 2));
  });
  // Two processes of this test run: itself and its parent, both alive.
  record(folders[0], process.pid, A);
  record(folders[1], process.ppid, A);
  const herdr = require('./peernode').fakeHerdr({ sessionId: A });
  const api = create({
    root: home, outDir: path.join(home, 'out'), port: 18769, runner: herdr.runner, homeDir: home, tempRoots: [], projectsDir: path.join(folders[0], 'projects'), claudeSessionsDir: path.join(folders[0], 'sessions'),
    claudeHomes: [folders[1]], codexSessionsDir: path.join(home, 'codex'), copilotHomeDir: path.join(home, 'copilot'), pinsFile: path.join(home, 'pins.json'), starsFile: path.join(home, 'stars.json'),
    sheetFlagsFile: path.join(home, 'flags.json'), hiddenFile: path.join(home, 'hidden.json'), replyQueueFile: path.join(home, 'queue.json'), folderPinsFile: path.join(home, 'folderpins.json'),
    permissionsFile: path.join(home, 'perm.json'), permissionsHookFile: path.join(home, 'perm-hook.json'), env: {},
  });
  t.after(() => api.close());
  return (await api.scan({ fresh: true }))[0].panes[0];
}

test('two processes on one session under two folders: the pane names no folder, so the chip reads the log\'s account, live and not dimmed', async (t) => {
  for (const newest of [0, 1]) {
    const pane = await switched(t, { newest });
    assert.equal('folder' in pane, false);
    const said = chip.view({ runsOn: LOG, folder: pane.folder, live: true });
    assert.deepEqual([said.account, said.model, said.dim, said.source], ['second', 'Sonnet 5.5', false, 'From the session log. The model is the one on its latest reply.']);
  }
});

// ---------------------------------------------------------------- another machine

const RUNS = { folder: '~/.claude-second', model: 'claude-opus-5-5' };

test('a far list keeps the two names a session runs on, cut to their caps, and nothing else of them', () => {
  const list = (runs_on) => shape.shapeList({ api: 1, machine: { id: 'sigma', tier: 'shared' }, rev: 'a'.repeat(16), sessions: [{ id: A, stamp: 'b'.repeat(16), runs_on }] }).value.sessions[0].runs_on;
  assert.deepEqual(list({ ...RUNS, secret: 'no', extra: { deep: 1 } }), RUNS);
  const whole = { ...RUNS, effort: 'high', tokens: 293_000, percent: 73, window: 1_000_000, rolls: 2, summaries: 0 };
  assert.deepEqual(list(whole), whole, 'the effort and the counts travel to a near machine');
  assert.deepEqual(list({ effort: 'e'.repeat(40) }), { effort: 'e'.repeat(16) });
  assert.deepEqual(list({ effort: 3, tokens: '7', percent: 1000, window: -1, rolls: 1.5, summaries: 1e9 }), {});
  assert.equal(list({ model: 'm'.repeat(500) }).model.length, 120);
  assert.equal(list({ folder: 'f'.repeat(500) }).folder.length, 200);
  assert.deepEqual(list({ folder: 7, model: ['x'] }), {});
  assert.equal(list('~/.claude'), undefined);
  assert.equal(list(undefined), undefined);
});

test('a session of another machine shows what that machine\'s node reports: the running pane\'s folder over the log\'s', async (t) => {
  const C = 'cccccccc-3333-4333-8333-333333333333';
  const second = require('./peerkit').tmp('runs-');
  const far = await fullNode(t, { id: 'sigma', label: 'sigma-1', tier: 'shared', session: C, own: [{ id: C, object: object(C), order: 1796637600 }], claudeHomes: [second] });
  const index = path.join(far.outDir, 'live', 'index.json');
  const say = (runs_on) => { const data = JSON.parse(fs.readFileSync(index, 'utf8')); data.conversations[0].runs_on = runs_on; fs.writeFileSync(index, JSON.stringify(data)); };
  say(RUNS);
  const near = await fullNode(t, { links: [{ id: 'sigma', label: 'sigma-1', tier: 'shared', kind: 'socket', socket: far.lane }] });
  const entry = async () => ((await near.request('/setup/transcript-reader/out/live/index.json')).json || { conversations: [] }).conversations.find((c) => c.id === C);
  assert.deepEqual((await until(async () => { const found = await entry(); return found && found.runs_on && found; }, { what: 'the far session' })).runs_on, RUNS);
  // A process record on the far machine: its running pane's folder is what is listed, and a change of it alone moves the list's revision.
  record(far.base, process.pid, C);
  await until(async () => { const found = await entry(); return found.runs_on.folder === far.base && found; }, { what: 'the running folder' });
  // A second process on the session under another folder: no one folder is the pane's, so the log's is listed again.
  record(second, process.ppid, C);
  await until(async () => { const found = await entry(); return found.runs_on.folder === RUNS.folder && found; }, { what: 'the log\'s folder' });
});

test('a far session whose node reports nothing has no runs_on', async (t) => {
  const C = 'cccccccc-3333-4333-8333-333333333333';
  const far = await fullNode(t, { id: 'sigma', label: 'sigma-1', tier: 'shared', session: C, own: [{ id: C, object: object(C), order: 1796637600 }] });
  const near = await fullNode(t, { links: [{ id: 'sigma', label: 'sigma-1', tier: 'shared', kind: 'socket', socket: far.lane }] });
  const found = await until(async () => ((await near.request('/setup/transcript-reader/out/live/index.json')).json || { conversations: [] }).conversations.find((c) => c.id === C), { what: 'the far session' });
  assert.equal('runs_on' in found, false);
});
