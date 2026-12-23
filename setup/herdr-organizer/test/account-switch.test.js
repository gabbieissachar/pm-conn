'use strict';

// The organizer's two copy-only actions for switching a Claude session to another account (`account-switch-accounts`, `account-switch-command`).
// The server never copies anything and never starts the tool with `--execute`: it asks the tool's own read-only preview and builds the line the
// page copies. These tests drive it with a fake runner (the tool's answers are stubs), and once against the real tool in a scratch home.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const { startServer, client, restartFixture, tempTree } = require('./helpers');
const { defaultRunner } = require('../adapter');

const TOOL = '/fixture/tools/claude-account-switch.py';
const ID = (n) => `aaaaaaa${n}-bbbb-4ccc-8ddd-00000000000${n}`;
const ok = (value) => ({ code: 0, stdout: JSON.stringify(value), stderr: '', timedOut: false, truncated: false });
const ACCOUNTS = { accounts: [{ name: 'work', kind: 'work' }, { name: 'personal', kind: 'personal' }, { name: 'personal-2', kind: 'personal' }] };
const READY = (id, extra = {}) => ({ session_id: id, from: 'personal-2', to: 'personal', from_kind: 'personal', to_kind: 'personal', state: 'ready', files: 4, bytes: 123456, new: 4, extend: 0, same: 0, problems: [], resume_command: 'x', ...extra });

// The tool's stand-in: `--list-accounts --json` answers the account list, a preview answers per session id.
function toolStub(previews = {}, accounts = ACCOUNTS) {
  const calls = [];
  const handle = (file, args) => {
    if (file !== 'python3') return undefined;
    calls.push(args.slice());
    if (args.includes('--list-accounts')) return typeof accounts === 'function' ? accounts() : ok(accounts);
    const answer = previews[args[1]];
    return typeof answer === 'function' ? answer(args) : answer || ok(READY(args[1]));
  };
  return { handle, calls };
}

async function withServer(options, body, serverOptions = {}) {
  const stub = toolStub(options.previews, options.accounts);
  const { tree, fake, root } = restartFixture({ handle: stub.handle, extra: options.extra });
  const server = await startServer({ runner: fake.runner, env: { CLAUDE_CONFIG_DIR: root }, ...serverOptions });
  try {
    const { post } = await client(server);
    await body({ post, stub, fake, root, server });
  } finally { await server.close(); tree.cleanup(); }
}

test('account-switch-accounts: lists the names and kinds the tool reads from the account map, and nothing else', async () => {
  await withServer({}, async ({ post, stub, server }) => {
    const response = await post('account-switch-accounts');
    assert.equal(response.status, 200);
    assert.deepEqual(response.json.data, { accounts: ACCOUNTS.accounts, error: null, max_sessions: 16 });
    assert.deepEqual(stub.calls, [[TOOL, '--list-accounts', '--json']], 'the fixed argument shape, nothing from the browser');
    assert.equal(server.api.ACTIONS['account-switch-accounts'].tier, 0);
  });
});

test('account-switch-accounts: an unreadable map is an error the page can show, with no path in it; a tool that does not answer is a 502', async () => {
  const broken = () => ok({ accounts: [], error: 'There is no account map at ~/.config/conn/claude-accounts.json.\nCreate it with the accounts you use, for example:\n  {"accounts": {}}' });
  await withServer({ accounts: broken }, async ({ post }) => {
    const response = await post('account-switch-accounts');
    assert.equal(response.status, 200);
    assert.deepEqual(response.json.data.accounts, []);
    assert.equal(response.json.data.error, 'There is no account map at ~/.config/conn/claude-accounts.json.', 'the first line only: the example is for a terminal');
  });
  const elsewhere = () => ok({ accounts: [], error: 'The folder /Users/someone/.claude-x/projects of 11111111-1111-4111-8111-111111111111 cannot be read.' });
  await withServer({ accounts: elsewhere }, async ({ post }) => {
    const response = await post('account-switch-accounts');
    assert.equal(response.json.data.error, 'The folder [path] of [id] cannot be read.', 'any other path or session id is scrubbed');
    assert.equal(response.raw.includes('someone'), false);
  });
  await withServer({ accounts: () => ({ code: 1, stdout: 'not json', stderr: '/secret/path boom', timedOut: false, truncated: false }) }, async ({ post }) => {
    const response = await post('account-switch-accounts');
    assert.equal(response.status, 502);
    assert.equal(response.raw.includes('/secret/path'), false);
  });
});

test('account-switch-accounts: a name or kind the page could not trust is dropped', async () => {
  await withServer({ accounts: () => ok({ accounts: [{ name: 'ok', kind: 'personal' }, { name: 'Bad Name', kind: 'personal' }, { name: 'x', kind: 'staff' }, null, { name: '--execute', kind: 'work' }] }) }, async ({ post }) => {
    assert.deepEqual((await post('account-switch-accounts')).json.data.accounts, [{ name: 'ok', kind: 'personal' }]);
  });
});

test('account-switch-command: one --execute line per session the tool says can go on, from the live pane\'s own session id', async () => {
  await withServer({ previews: { [ID(4)]: ok(READY(ID(4), { files: 2, bytes: 2048 })) } }, async ({ post, stub, root }) => {
    const response = await post('account-switch-command', { panes: ['project-a|wX:p2|aaaaaaa2', 'project-a|wX:p4|aaaaaaa4', 'project-a|wX:p2|aaaaaaa2'], to: 'personal' });
    assert.equal(response.status, 200);
    const data = response.json.data;
    assert.deepEqual(data.ready, [
      { label: '', herdr_session: 'project-a', pane_id: 'wX:p2', id: 'aaaaaaa2', from: 'personal-2', to: 'personal', state: 'ready', files: 4, bytes: 123456, next_step: 'python3 /fixture/tools/workspace-organizer.py --session project-a switch-restart --pane wX:p2:aaaaaaa2 --to personal' },
      { label: '', herdr_session: 'project-a', pane_id: 'wX:p4', id: 'aaaaaaa4', from: 'personal-2', to: 'personal', state: 'ready', files: 2, bytes: 2048, next_step: 'python3 /fixture/tools/workspace-organizer.py --session project-a switch-restart --pane wX:p4:aaaaaaa4 --to personal' },
    ]);
    assert.deepEqual(data.skipped, []);
    assert.deepEqual(data.command.split('\n'), [
      `python3 ${TOOL} ${ID(2)} --to personal --execute`,
      `python3 ${TOOL} ${ID(4)} --to personal --execute`,
    ]);
    const previews = stub.calls.filter((args) => !args.includes('--list-accounts'));
    assert.deepEqual(previews, [[TOOL, ID(2), '--to', 'personal', '--json'], [TOOL, ID(4), '--to', 'personal', '--json']], 'a preview is all the server ever runs');
    assert.equal(stub.calls.flat().some((arg) => ['--execute', '--fm-home', '--from'].includes(arg)), false);
    assert.equal(response.raw.replace(JSON.stringify(data.command).slice(1, -1), '').includes('-bbbb-4ccc'), false, 'the full session id is only in the command line');
    assert.equal(response.raw.includes(root), false, 'no private path leaves the server');
  });
});

test('account-switch-command: a session that is already switched is ready (the command prints its resume line), a refused one is skipped with the tool\'s reason', async () => {
  const guard = ok({ ...READY(ID(4)), state: 'refused', from: null, files: 0, bytes: 0, problems: [`Refused: 'work' is a work account and 'personal' is a personal one. Work data stays in work accounts, so a session is never copied from a work account into a personal one. This cannot be overridden. ${ID(4)}`], resume_command: null });
  await withServer({ previews: { [ID(2)]: ok(READY(ID(2), { state: 'up_to_date', new: 0, same: 4, bytes: 0 })), [ID(4)]: guard } }, async ({ post }) => {
    const response = await post('account-switch-command', { panes: ['project-a|wX:p2|aaaaaaa2', 'project-a|wX:p4|aaaaaaa4'], to: 'personal' });
    const data = response.json.data;
    assert.deepEqual(data.ready.map((item) => [item.pane_id, item.state, item.bytes]), [['wX:p2', 'up_to_date', 0]]);
    assert.equal(data.skipped.length, 1);
    assert.equal(data.skipped[0].label, 'wX:p4');
    assert.match(data.skipped[0].state, /work account/);
    assert.equal(data.skipped[0].state.includes(ID(4)), false, 'a session id in the tool\'s words is scrubbed');
    assert.equal(data.command, `python3 ${TOOL} ${ID(2)} --to personal --execute`, 'the refused session has no command');
  });
});

test('account-switch-command: a tool answer the server cannot read or that took too long skips the session and builds nothing for it', async () => {
  const garbled = { code: 0, stdout: 'Traceback (most recent call last)', stderr: '', timedOut: false, truncated: false };
  const slow = { code: -1, stdout: '', stderr: '', timedOut: true, truncated: false };
  const odd = ok({ state: 'surprise' });
  await withServer({ previews: { [ID(2)]: garbled, [ID(4)]: slow, [ID(6)]: odd } }, async ({ post }) => {
    const response = await post('account-switch-command', { panes: ['project-a|wX:p2|aaaaaaa2', 'project-a|wX:p4|aaaaaaa4', 'project-b|wY:p1|aaaaaaa6'], to: 'personal' });
    const data = response.json.data;
    assert.deepEqual(data.ready, []);
    assert.deepEqual(data.skipped.map((item) => [item.label, item.state]), [['wX:p2', 'could not be checked'], ['wX:p4', 'the check took too long'], ['wY:p1', 'could not be checked']]);
    assert.equal(data.command, null);
  });
});

test('account-switch-command: a firstmate row, a codex pane, a reused pane id and a stopped session are skipped before the tool is asked about them', async () => {
  await withServer({}, async ({ post, stub }) => {
    const response = await post('account-switch-command', { panes: ['project-a|wS:p1|aaaaaaa5', 'project-a|wX:p3|aaaaaaa3', 'project-a|wX:p2|aaaaaaa9', 'stopped-one|wX:p2|aaaaaaa2', 'project-a|wX:p2|aaaaaaa2'], to: 'personal' });
    const data = response.json.data;
    assert.deepEqual(data.skipped.map((item) => [item.label, item.state]), [
      ['ship-one', 'a firstmate session, or one the gauge cannot name'],
      ['wX:p3', 'no live Claude pane'],
      ['wX:p2', 'runs another session now'],
      ['wX:p2', 'session not running'],
    ]);
    assert.deepEqual(data.ready.map((item) => item.pane_id), ['wX:p2']);
    assert.deepEqual(stub.calls.filter((args) => !args.includes('--list-accounts')).map((args) => args[1]), [ID(2)], 'the tool is only asked about the one session left');
  });
});

test('account-switch-command: a session id that is not the standard shape never reaches a command', async () => {
  const weird = 'aaaaaaa8-weird-id-without-uuid-shape';
  await withServer({ extra: [{ pane: 'wX:p8', session: weird }] }, async ({ post, stub }) => {
    const response = await post('account-switch-command', { panes: ['project-a|wX:p8|aaaaaaa8'], to: 'personal' });
    assert.deepEqual(response.json.data.skipped.map((item) => [item.label, item.state]), [['wX:p8', 'its session id is not a standard one']]);
    assert.equal(response.json.data.command, null);
    assert.equal(stub.calls.some((args) => args.includes(weird)), false);
  });
});

test('account-switch-accounts says how many sessions one press may take, and account-switch-command refuses more in plain words instead of "pick one"', async () => {
  await withServer({}, async ({ post, fake }) => {
    const limit = (await post('account-switch-accounts')).json.data.max_sessions;
    assert.equal(limit, 16);
    const many = (count) => Array.from({ length: count }, (_, n) => `project-a|wX:p${n + 10}|aaaaaaa2`);
    const over = await post('account-switch-command', { panes: many(limit + 1), to: 'personal' });
    assert.equal(over.status, 400);
    assert.equal(over.json.code, 'too_many_sessions');
    assert.match(over.json.message, /at most 16 sessions at a time/);
    assert.equal(fake.calls.some((call) => call.args.includes('--json') && !call.args.includes('--list-accounts')), false, 'nothing is previewed for a request that is refused');
    const exact = await post('account-switch-command', { panes: many(limit), to: 'personal' });
    assert.equal(exact.status, 200, 'the number itself is allowed');
  });
});

test('account-switch-command: previews run a few at a time and the answer keeps the order of the references', async () => {
  const ids = [2, 4, 6];
  let running = 0;
  let peak = 0;
  const previews = Object.fromEntries(ids.map((n) => [ID(n), async (args) => {
    running += 1; peak = Math.max(peak, running);
    await new Promise((resolve) => setTimeout(resolve, n === 2 ? 40 : 5));
    running -= 1;
    return ok(READY(args[1], { files: n }));
  }]));
  await withServer({ previews }, async ({ post }) => {
    const response = await post('account-switch-command', { panes: ['project-a|wX:p2|aaaaaaa2', 'project-a|wX:p4|aaaaaaa4', 'project-b|wY:p1|aaaaaaa6'], to: 'personal' });
    assert.deepEqual(response.json.data.ready.map((item) => item.files), [2, 4, 6], 'the slowest preview is first, and still first in the answer');
    assert.deepEqual(response.json.data.command.split('\n').map((line) => line.split(' ')[2]), [ID(2), ID(4), ID(6)]);
    assert.ok(peak > 1 && peak <= 4, `previews overlap, at most four at a time (peak ${peak})`);
  });
});

test('account-switch-command: a pane with a typed /clear that Herdr still reports under the old id is skipped, because its session id is the old conversation', async () => {
  const tree = tempTree('herdr-organizer-switch-clear-');
  const record = { version: 1, run_id: 'handoff-20261026-010000-aaaaaa', session: 'project-a', started_at: '2026-10-26T01:00:00+00:00', confirm: 'handoff-restart:project-a:x', panes: {
    'wX:p2': { pane_id: 'wX:p2', id8_before: 'aaaaaaa2', id8_after: 'aaaaaaa2', label: 'x', step: 'clear', state: 'typed_unconfirmed', reason: 'typed_unconfirmed', updated_at: '2026-10-26T01:25:13+00:00', document: '/Users/someone/private/handoff.md', clear_typed_at: '2026-10-26T01:25:13+00:00' },
  } };
  tree.write('tools/state/workspace-organizer/handoff-runs/handoff-20261026-010000-aaaaaa.json', JSON.stringify(record));
  const stub = toolStub();
  const { tree: paneTree, fake, root } = restartFixture({ handle: stub.handle });
  const server = await startServer({ runner: fake.runner, toolRoot: tree.abs('tools'), env: { CLAUDE_CONFIG_DIR: root }, now: () => new Date('2026-10-26T02:30:00Z') });
  try {
    const { post } = await client(server);
    const response = await post('account-switch-command', { panes: ['project-a|wX:p2|aaaaaaa2', 'project-a|wX:p4|aaaaaaa4'], to: 'personal' });
    const data = response.json.data;
    assert.deepEqual(data.ready.map((item) => item.pane_id), ['wX:p4']);
    assert.deepEqual(data.skipped.map((item) => [item.pane_id, item.state]), [['wX:p2', 'cleared with /clear and Herdr still reports the old session']]);
    assert.equal(stub.calls.some((args) => args.includes(ID(2))), false, 'the old conversation is never previewed');
    assert.equal(response.raw.includes('/Users/someone'), false);
  } finally { await server.close(); paneTree.cleanup(); for (const rel of ['tools/state/workspace-organizer/handoff-runs']) tree.sweep(rel); for (const rel of ['tools/state/workspace-organizer/handoff-runs', 'tools/state/workspace-organizer', 'tools/state', 'tools']) tree.trackDir(rel); tree.cleanup(); }
});

test('account-switch-command: a skipped session names its pane, so the page can say which row it was', async () => {
  const guard = ok({ ...READY(ID(4)), state: 'refused', from: null, files: 0, bytes: 0, problems: ['Refused: a work account'], resume_command: null });
  await withServer({ previews: { [ID(4)]: guard } }, async ({ post }) => {
    const response = await post('account-switch-command', { panes: ['project-a|wX:p4|aaaaaaa4', 'project-a|wS:p1|aaaaaaa5', 'stopped-one|wX:p2|aaaaaaa2'], to: 'personal' });
    assert.deepEqual(response.json.data.skipped.map((item) => [item.herdr_session, item.pane_id, item.id]), [
      ['project-a', 'wS:p1', 'aaaaaaa5'],
      ['stopped-one', 'wX:p2', 'aaaaaaa2'],
      ['project-a', 'wX:p4', 'aaaaaaa4'],
    ], 'every skipped item carries the Herdr session, the pane and the first 8 characters, never more of the id');
  });
});

test('account-switch-command: the account must be well formed and in the map, and the references well formed; a refused request starts nothing', async () => {
  await withServer({}, async ({ post, fake }) => {
    for (const to of ['', 'Personal', 'a b', '--execute', '-x', 'a'.repeat(33), "a'b", 'a;id', 7, null]) {
      assert.equal((await post('account-switch-command', { panes: ['project-a|wX:p2|aaaaaaa2'], to })).status, 400, JSON.stringify(to));
    }
    for (const panes of [[], 'project-a|wX:p2|aaaaaaa2', ['bad ref'], ['project-a|wX:p2'], ['project-a|wX:p2|aaaaaaa2; id'], [1]]) {
      assert.equal((await post('account-switch-command', { panes, to: 'personal' })).status, 400, JSON.stringify(panes));
    }
    assert.equal((await post('account-switch-command', { panes: ['project-a|wX:p2|aaaaaaa2'] })).status, 400);
    assert.equal((await post('account-switch-command', { to: 'personal' })).status, 400);
    for (const extra of [{ execute: true }, { flags: ['--force'] }, { text: 'x' }, { fm_home: '/tmp/x' }, { from: 'work' }]) {
      assert.equal((await post('account-switch-command', { panes: ['project-a|wX:p2|aaaaaaa2'], to: 'personal', ...extra })).status, 400, JSON.stringify(extra));
    }
    assert.equal(fake.calls.length, 0, 'a refused request spawns nothing');
    const unknown = await post('account-switch-command', { panes: ['project-a|wX:p2|aaaaaaa2'], to: 'not-in-the-map' });
    assert.equal(unknown.status, 409);
    assert.equal(unknown.json.code, 'unknown_account');
    assert.equal(fake.calls.some((call) => call.args.includes('--json') && call.args.includes(ID(2))), false, 'no session is previewed for an account that is not in the map');
  });
});

test('account-switch-command: an unreadable account map is a 409 with the tool\'s words, and nothing is previewed', async () => {
  await withServer({ accounts: () => ok({ accounts: [], error: 'The account map ~/.config/conn/claude-accounts.json is not valid JSON (JSONDecodeError).\nFor example:\n  {}' }) }, async ({ post, stub }) => {
    const response = await post('account-switch-command', { panes: ['project-a|wX:p2|aaaaaaa2'], to: 'personal' });
    assert.equal(response.status, 409);
    assert.equal(response.json.code, 'account_map');
    assert.match(response.json.message, /not valid JSON/);
    assert.match(response.json.message, /~\/\.config\/conn\/claude-accounts\.json/, 'the map\'s own file name is kept, not turned into [path]');
    assert.equal(stub.calls.some((args) => args.includes('--json') && !args.includes('--list-accounts')), false);
  });
});

test('account-switch-command: a tool path with a space is quoted as one word, and a path that cannot be written on one line builds no command', async () => {
  const spaced = '/fixture/my tools';
  const stub = toolStub();
  const { tree, fake, root } = restartFixture({ handle: stub.handle });
  const server = await startServer({ runner: fake.runner, env: { CLAUDE_CONFIG_DIR: root }, toolRoot: spaced });
  try {
    const { post } = await client(server);
    const response = await post('account-switch-command', { panes: ['project-a|wX:p2|aaaaaaa2'], to: 'personal' });
    assert.equal(response.json.data.command, `python3 '/fixture/my tools/claude-account-switch.py' ${ID(2)} --to personal --execute`);
  } finally { await server.close(); tree.cleanup(); }
  const hidden = restartFixture({ handle: toolStub().handle });
  const odd = await startServer({ runner: hidden.fake.runner, env: { CLAUDE_CONFIG_DIR: hidden.root }, toolRoot: '/fixture/tools\nbad' });
  try {
    const { post } = await client(odd);
    const response = await post('account-switch-command', { panes: ['project-a|wX:p2|aaaaaaa2'], to: 'personal' });
    assert.equal(response.status, 409);
    assert.equal(response.json.code, 'tool_path');
  } finally { await odd.close(); hidden.tree.cleanup(); }
});

test('account-switch-command: the same pane can still be ticked for the handoff restart (the shared reference check changed nothing there)', async () => {
  await withServer({}, async ({ post }) => {
    const response = await post('handoff-restart-command', { panes: ['project-a|wX:p2|aaaaaaa2'] });
    assert.equal(response.status, 200);
    assert.deepEqual(response.json.data.ready, [{ label: '', herdr_session: 'project-a', pane_id: 'wX:p2', id: 'aaaaaaa2' }], 'the full session id never joins the handoff answer');
  });
});

// The real tool in a scratch home: the page's preview, the copied command run as the owner would run it, and the guard.
test('account-switch-command, end to end with the real tool: a ready session, a refused work-to-personal one, and the copied command makes a byte-identical copy', async () => {
  const toolRoot = path.resolve(__dirname, '..', '..', 'herdr');
  const tree = tempTree('herdr-organizer-switch-e2e-');
  const home = tree.mkdir('home');
  const real = tree.real;
  const usage = JSON.stringify({ type: 'assistant', timestamp: new Date(Date.now() - 60000).toISOString(), message: { model: 'claude-x', usage: { input_tokens: 10, cache_creation_input_tokens: 1000, cache_read_input_tokens: 99000 } } });
  const log = `${usage}\n{"made":"up line"}\n`;
  for (const folder of ['.claude', '.claude-personal', '.claude-personal-2']) tree.mkdir(`home/${folder}/projects`);
  const mapFile = tree.write('home/.config/conn/claude-accounts.json', JSON.stringify({ accounts: {
    work: { config_dir: '~/.claude', kind: 'work' },
    personal: { config_dir: '~/.claude-personal', kind: 'personal' },
    'personal-2': { config_dir: '~/.claude-personal-2', kind: 'personal' },
  } }));
  fs.chmodSync(mapFile, 0o600);
  tree.write(`home/.claude-personal-2/projects/-proj/${ID(2)}.jsonl`, log);
  tree.write(`home/.claude-personal-2/projects/-proj/${ID(2)}/subagents/agent-a.jsonl`, '{"agent":"a"}\n');
  tree.write(`home/.claude/projects/-proj/${ID(4)}.jsonl`, log);
  const childEnv = { HOME: path.join(real, 'home'), PATH: process.env.PATH, PYTHONDONTWRITEBYTECODE: '1' };
  const { tree: paneTree, fake } = restartFixture({
    handle: async (file, args, options) => (file === 'python3' ? defaultRunner(file, args, { env: childEnv, timeoutMs: 60000 }) : undefined),
  });
  const server = await startServer({ runner: fake.runner, env: childEnv, toolRoot, homeDir: path.join(real, 'home') });
  try {
    const { post } = await client(server);
    const accounts = await post('account-switch-accounts');
    assert.deepEqual(accounts.json.data.accounts.map((item) => `${item.name}:${item.kind}`), ['work:work', 'personal:personal', 'personal-2:personal']);
    const response = await post('account-switch-command', { panes: ['project-a|wX:p2|aaaaaaa2', 'project-a|wX:p4|aaaaaaa4'], to: 'personal' });
    assert.equal(response.status, 200, response.raw);
    const data = response.json.data;
    assert.deepEqual(data.ready.map((item) => [item.pane_id, item.from, item.state, item.files]), [['wX:p2', 'personal-2', 'ready', 2]]);
    assert.deepEqual(data.skipped.map((item) => item.label), ['wX:p4']);
    assert.match(data.skipped[0].state, /work account/);
    assert.equal(data.command, `python3 ${toolRoot}/claude-account-switch.py ${ID(2)} --to personal --execute`);
    assert.equal(fs.existsSync(path.join(real, 'home', '.claude-personal', 'projects', '-proj')), false, 'the page only previews: nothing was copied');
    const run = spawnSync('/bin/sh', ['-c', data.command], { env: childEnv, encoding: 'utf8', cwd: real });
    assert.equal(run.status, 0, run.stderr);
    for (const rel of [`${ID(2)}.jsonl`, `${ID(2)}/subagents/agent-a.jsonl`]) {
      const target = path.join(real, 'home', '.claude-personal', 'projects', '-proj', rel);
      assert.equal(fs.readFileSync(target, 'utf8'), fs.readFileSync(path.join(real, 'home', '.claude-personal-2', 'projects', '-proj', rel), 'utf8'));
    }
    const again = await post('account-switch-command', { panes: ['project-a|wX:p2|aaaaaaa2'], to: 'personal' });
    assert.deepEqual(again.json.data.ready.map((item) => [item.state, item.bytes]), [['up_to_date', 0]], 'after the copy the page sees the session as up to date');
  } finally {
    await server.close();
    paneTree.cleanup();
    tree.sweep('home/.claude-personal/projects/-proj');
    tree.sweep(`home/.claude-personal/projects/-proj/${ID(2)}/subagents`);
    for (const rel of [`home/.claude-personal/projects/-proj/${ID(2)}/subagents`, `home/.claude-personal/projects/-proj/${ID(2)}`, 'home/.claude-personal/projects/-proj']) tree.trackDir(rel);
    tree.cleanup();
  }
});
