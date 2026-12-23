'use strict';

// Tests for what the reader's Send does around Herdr's `agent prompt` (api.js sendPrompt, sendconfirm.js). Run from the repo root:
//   node --test setup/transcript-reader/sendconfirm.test.js
// Herdr is a stand-in that records every call and shows a screen the test sets; the session log is a scratch file the test writes to the way Claude Code
// would. Nothing reaches a real pane, and the fixtures hold only invented words.
//
//   A  after Herdr has typed the message the server reads the session's log for it: delivered, queued (the agent was working), answered a dialog, or not delivered.
//   B  nothing is typed while a choice prompt or question dialog is on the pane's screen.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const http = require('http');
const os = require('os');
const path = require('path');
const { create, TOKEN_HEADER } = require('./api');
const sendConfirm = require('./sendconfirm');

const SESSION = 'aaaaaaaa-1111-4111-8111-111111111111';
const WORKING = 'bbbbbbbb-2222-4222-8222-222222222222';
const STAMP = '2026-12-10T05:00:00.000Z';

// A folder tree as the reader's server reads one: the reading list, the session logs and nothing else.
function fixtureTree() {
  const base = fs.mkdtempSync(path.join(os.tmpdir(), 'send-confirm-'));
  const root = path.join(base, 'repo');
  const outDir = path.join(root, 'setup', 'transcript-reader', 'out');
  const projectsDir = path.join(base, 'projects');
  fs.mkdirSync(outDir, { recursive: true });
  fs.mkdirSync(path.join(projectsDir, '-Users-someone-home'), { recursive: true });
  fs.mkdirSync(path.join(base, 'codex'), { recursive: true });
  fs.writeFileSync(path.join(outDir, 'sessions.txt'), `${SESSION}\n${WORKING}\n`);
  fs.writeFileSync(path.join(outDir, 'prototype.stamp'), String(Date.now() / 1000 + 60));
  const logOf = (id) => path.join(projectsDir, '-Users-someone-home', id + '.jsonl');
  for (const id of [SESSION, WORKING]) fs.writeFileSync(logOf(id), JSON.stringify({ type: 'user', timestamp: STAMP, message: { role: 'user', content: 'an earlier message' } }) + '\n');
  const config = path.join(base, 'config');
  return {
    base, root, outDir, projectsDir, logOf,
    claudeSessionsDir: path.join(base, 'sessions'), codexSessionsDir: path.join(base, 'codex'), copilotHomeDir: path.join(base, 'copilot'),
    pinsFile: path.join(config, 'pins.json'), starsFile: path.join(config, 'stars.json'), sheetFlagsFile: path.join(config, 'sheet-flags.json'), hiddenFile: path.join(config, 'hidden.json'),
    cleanup: () => fs.rmSync(base, { recursive: true, force: true }),
  };
}

// A Herdr with one idle Claude pane (and one working), that shows the screen the test gives it.
function fakeHerdr() {
  const ok = (stdout) => ({ code: 0, stdout, stderr: '', timedOut: false, truncated: false });
  const herdr = {
    status: 'idle',
    screen: '\n  ❯ \n\n  ? for shortcuts\n',
    readFails: false,
    calls: [],
    // Runs with the text of each `agent prompt`, as Claude Code would write its log when it takes the message.
    onPrompt: () => {},
  };
  const pane = (id, label, session) => ({ pane_id: id, tab_id: 'w1:t1', label, agent: 'claude', agent_status: herdr.status, agent_session: { value: session } });
  herdr.runner = async (file, args) => {
    herdr.calls.push({ file, args: args.slice() });
    if (args[0] === 'session') return ok(JSON.stringify({ sessions: [{ name: 'work', default: false, running: true }] }));
    if (args[2] === 'api' && args[3] === 'snapshot') return ok(JSON.stringify({ result: { snapshot: { focused_pane_id: 'w1:p1', panes: [pane('w1:p1', 'notebook-dev', SESSION), { ...pane('w1:p2', 'busy-one', WORKING), agent_status: 'working' }], tabs: [] } } }));
    if (args[2] === 'pane' && args[3] === 'process-info') return ok(JSON.stringify({ result: { process_info: { foreground_processes: [{ pid: 4242, argv0: 'claude' }] } } }));
    if (args[2] === 'agent' && args[3] === 'read') return herdr.readFails ? { code: 1, stdout: '{"error":{"code":"agent_not_found"}}', stderr: '', timedOut: false, truncated: false } : ok(herdr.screen);
    if (args[2] === 'agent' && args[3] === 'send-keys') return ok('{}');
    if (args[2] === 'agent' && args[3] === 'prompt') { herdr.onPrompt(args[5], args[4]); return ok('{}'); }
    return { code: 1, stdout: '', stderr: 'unexpected command', timedOut: false, truncated: false };
  };
  const where = (verb) => herdr.calls.filter((call) => call.args[2] === 'agent' && call.args[3] === verb);
  herdr.prompts = () => where('prompt');
  herdr.keys = () => where('send-keys');
  herdr.reads = () => where('read');
  return herdr;
}

// The server around that Herdr. `onPause` runs at each wait between two reads of the log (a quarter of a second; the 40 ms between clearing keys are not counted), with how many there have been.
function start({ onPause = () => {} } = {}) {
  const tree = fixtureTree();
  const herdr = fakeHerdr();
  const state = { pauses: 0, notes: [] };
  const api = create({
    root: tree.root, outDir: tree.outDir, port: 1, runner: herdr.runner, projectsDir: tree.projectsDir, claudeSessionsDir: tree.claudeSessionsDir, codexSessionsDir: tree.codexSessionsDir,
    copilotHomeDir: tree.copilotHomeDir, pinsFile: tree.pinsFile, starsFile: tree.starsFile, sheetFlagsFile: tree.sheetFlagsFile, hiddenFile: tree.hiddenFile,
    log: (line) => state.notes.push(line), pause: async (ms) => { if (ms === 250) { state.pauses += 1; onPause(state.pauses); } }, rebuildEveryMs: 0,
  });
  return { tree, herdr, api, state, append: (id, record) => fs.appendFileSync(tree.logOf(id), JSON.stringify(record) + '\n') };
}

const user = (text, extra = {}) => ({ type: 'user', timestamp: STAMP, message: { role: 'user', content: text }, ...extra });

test('A: the message is in the log as a user record: delivered', async (t) => {
  const lab = start();
  t.after(lab.tree.cleanup);
  lab.herdr.onPrompt = (text) => lab.append(SESSION, user(text));
  const sent = await lab.api.sendPrompt({ session_id: SESSION, text: 'Please look at the second table' }, { confirm: true });
  assert.deepEqual(sent.delivery, { state: 'delivered' });
  assert.equal(sent.label, 'notebook-dev');
  assert.equal(lab.herdr.prompts().length, 1);
  assert.equal(lab.state.pauses, 0, 'a message that is already in the log is not waited for');
});

test('A: a message that comes in after a few waits is still delivered, and an older message with the same words does not count', async (t) => {
  const lab = start({ onPause: (n) => { if (n === 3) lab.append(SESSION, user('Please look at the second table')); } });
  t.after(lab.tree.cleanup);
  // The same words were sent before: that record is older than this send, and the watch starts at the end of the log.
  lab.append(SESSION, user('Please look at the second table'));
  const sent = await lab.api.sendPrompt({ session_id: SESSION, text: 'Please look at the second table' }, { confirm: true });
  assert.deepEqual(sent.delivery, { state: 'delivered' });
  assert.equal(lab.state.pauses, 3);
});

test('A: the agent was working and queued it (queue-operation enqueue): queued', async (t) => {
  const lab = start();
  t.after(lab.tree.cleanup);
  lab.herdr.onPrompt = (text) => lab.append(WORKING, { type: 'queue-operation', operation: 'enqueue', timestamp: STAMP, sessionId: WORKING, content: text });
  const sent = await lab.api.sendPrompt({ session_id: WORKING, text: 'Add the fourth column too' }, { confirm: true });
  assert.deepEqual(sent.delivery, { state: 'queued' });
  assert.equal(sent.status, 'working');
});

test('A: the agent took it into the turn it was running (a queued_command attachment): queued', async (t) => {
  const lab = start();
  t.after(lab.tree.cleanup);
  lab.herdr.onPrompt = (text) => lab.append(WORKING, { type: 'attachment', timestamp: STAMP, attachment: { type: 'queued_command', prompt: text, origin: { kind: 'human' } } });
  const sent = await lab.api.sendPrompt({ session_id: WORKING, text: 'Add the fourth column too' }, { confirm: true });
  assert.deepEqual(sent.delivery, { state: 'queued' });
});

test('A: the message became the typed answer of a question dialog: answered a dialog, not a new message', async (t) => {
  const lab = start();
  t.after(lab.tree.cleanup);
  lab.herdr.onPrompt = (text) => lab.append(SESSION, {
    type: 'user', timestamp: STAMP, message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: 'toolu_1', content: 'User has answered your questions: ...' }] },
    toolUseResult: { questions: [{ question: 'Pick a colour' }], answers: { 'Pick a colour': text } },
  });
  const sent = await lab.api.sendPrompt({ session_id: SESSION, text: 'green please => just do it' }, { confirm: true });
  assert.deepEqual(sent.delivery, { state: 'answered_dialog' });
});

test('A: nothing in the log: not delivered, with the last lines of the screen from before the send', async (t) => {
  const lab = start();
  t.after(lab.tree.cleanup);
  lab.herdr.screen = '\n  ✻ Worked for 31s\n\n  ❯ \n  ? for shortcuts\n';
  const sent = await lab.api.sendPrompt({ session_id: SESSION, text: 'Is anyone there?' }, { confirm: true });
  assert.equal(sent.delivery.state, 'not_delivered');
  assert.deepEqual(sent.delivery.screen, ['  ✻ Worked for 31s', '  ❯', '  ? for shortcuts']);
  assert.equal(lab.state.pauses, 40, 'about ten seconds: forty waits of a quarter of a second');
  assert.equal(lab.herdr.prompts().length, 1, 'it was typed once, and is not typed again');
  assert.equal(lab.state.notes.length, 1, 'the server log keeps the screen for the next loss');
  assert.match(lab.state.notes[0], /notebook-dev/);
  assert.match(lab.state.notes[0], /Worked for 31s/);
  assert.doesNotMatch(lab.state.notes[0], /Is anyone there/, 'the log keeps the screen, not the words');
});

test('A: the log rewrites a message as Claude Code does (NFC, no invisible characters) and it is still found', async (t) => {
  const lab = start();
  t.after(lab.tree.cleanup);
  // Sent with decomposed letters, a zero-width space, a soft hyphen, a word joiner and a BOM; logged without them, composed.
  const typed = 'Tho\u0302ng tin mo\u031b\u0301i: m\u200bo\u00ad\u2060t\ufeff dong';
  lab.herdr.onPrompt = () => lab.append(SESSION, user('Th\u00f4ng tin m\u1edbi: mot dong'));
  const sent = await lab.api.sendPrompt({ session_id: SESSION, text: typed }, { confirm: true });
  assert.deepEqual(sent.delivery, { state: 'delivered' });
});

test('A: nothing is claimed when the log cannot be read: no delivery in the answer', async (t) => {
  const lab = start();
  t.after(lab.tree.cleanup);
  fs.unlinkSync(lab.tree.logOf(SESSION));
  const noLog = await lab.api.sendPrompt({ session_id: SESSION, text: 'Is the log there?' }, { confirm: true });
  assert.equal('delivery' in noLog, false);
  assert.equal(lab.state.pauses, 0);
  assert.equal(lab.herdr.prompts().length, 1, 'the message still went');
});

test('A: a slash command is not waited for (Claude Code may handle it itself, or start another log), and neither is a send that did not ask', async (t) => {
  const lab = start();
  t.after(lab.tree.cleanup);
  const command = await lab.api.sendPrompt({ session_id: SESSION, text: '/compact' }, { confirm: true });
  assert.equal('delivery' in command, false);
  const plain = await lab.api.sendPrompt({ session_id: SESSION, text: 'Nobody asked for the log' });
  assert.deepEqual(plain, { label: 'notebook-dev', herdr: 'work', status: 'idle' }, 'the drain and the board get the answer they always had');
  assert.equal(lab.state.pauses, 0);
});

test('A: the page\'s Send route answers with the delivery, and a lost message comes back as not_delivered', async (t) => {
  const tree = fixtureTree();
  const herdr = fakeHerdr();
  t.after(tree.cleanup);
  const notes = [];
  let api;
  const server = http.createServer((req, res) => { if (!api.handle(req, res)) { res.writeHead(404); res.end(); } });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise((resolve) => server.close(resolve)));
  const port = server.address().port;
  api = create({
    root: tree.root, outDir: tree.outDir, port, runner: herdr.runner, projectsDir: tree.projectsDir, claudeSessionsDir: tree.claudeSessionsDir, codexSessionsDir: tree.codexSessionsDir,
    copilotHomeDir: tree.copilotHomeDir, pinsFile: tree.pinsFile, starsFile: tree.starsFile, sheetFlagsFile: tree.sheetFlagsFile, hiddenFile: tree.hiddenFile,
    log: (line) => notes.push(line), pause: async () => {}, rebuildEveryMs: 0,
  });
  const origin = 'http://localhost:' + port;
  const post = (body) => new Promise((resolve, reject) => {
    const payload = JSON.stringify(body);
    const req = http.request({ host: '127.0.0.1', port, method: 'POST', path: '/api/transcript-reader/send', headers: { Host: 'localhost:' + port, Origin: origin, 'Content-Type': 'application/json', 'Content-Length': Buffer.byteLength(payload), [TOKEN_HEADER]: api.guard.token } }, (res) => {
      let raw = '';
      res.on('data', (chunk) => { raw += chunk; });
      res.on('end', () => resolve({ status: res.statusCode, json: JSON.parse(raw) }));
    });
    req.on('error', reject);
    req.end(payload);
  });
  herdr.onPrompt = (text) => fs.appendFileSync(tree.logOf(SESSION), JSON.stringify(user(text)) + '\n');
  const delivered = await post({ session_id: SESSION, text: 'This one arrives' });
  assert.equal(delivered.status, 200);
  assert.equal(delivered.json.label, 'notebook-dev');
  assert.deepEqual(delivered.json.delivery, { state: 'delivered' });
  herdr.onPrompt = () => {};
  const lost = await post({ session_id: SESSION, text: 'This one is lost' });
  assert.equal(lost.status, 200);
  assert.equal(lost.json.delivery.state, 'not_delivered');
  assert.deepEqual(lost.json.delivery.screen, ['  ❯', '  ? for shortcuts']);
});

// ------------------------------------------------------------------------------------------------------------------------------------ B

const FOOTERS = [
  ['an AskUserQuestion', '\n  ☐ Colour\n\n  Which colour should the header be?\n\n  ❯ 1. Green\n    2. Blue\n    3. Type something else\n\n  Enter to select · ↑/↓ to navigate · Esc to cancel\n'],
  ['a setup prompt over the idle input box', '\n  Teach auto mode about your environment?\n\n  ❯ 1. Yes\n    2. Not now\n    3. Don\'t show again\n\n  Enter to confirm · Esc to cancel\n'],
  ['a dialog with its footer boxed and a status line under it', '\n  ╭──────────────╮\n  │ Pick one     │\n  ╰──────────────╯\n  │ Enter to select · Esc to cancel\n  ~/work/app (main)\n'],
  // The bottom of screens captured from Claude Code 2.1.353: the footer changes with where the cursor is, and wraps or is cut in a narrow pane.
  ['a multi-select question', '\n  Which tools?\n  ❯ 1. [ ] Hammer\n    2. [ ] Saw\n    3. [ ] Type something else\n       Submit\n  ↑/↓ to navigate · space to toggle · esc to cancel\n'],
  ['a question with the cursor on "Type something else"', '\n  Which pet?\n    1. Dog\n    2. Cat\n  ❯ 3. Type something else\n  ↑/↓ to navigate · enter to submit · ctrl+g to edit in Vim · esc to cancel\n'],
  ['a multi-select question in a 30-column pane', '\n    3. [ ] Type something\n           else\n       Submit\n  space to toggle · esc to\n  cancel\n'],
  ['a question in a 30-column pane, its footer cut to the last words', '\n  ❯ 1. Dog\n    2. Cat\n    3. Type something else\n  esc to cancel\n'],
  ['"Type something else" in a 48-column pane', '\n  ❯ 3. Type something else\n  enter to submit · ctrl+g to edit in Vim ·\n  esc to cancel\n'],
  ['a plan approval', '\n   Would you like to proceed?\n   ❯ 1. Yes, and use auto mode\n     2. Yes, manually approve edits\n     3. Tell Claude what to change\n        shift+tab to approve with this feedback\n   ctrl+g to edit in Vim · ~/.claude/plans/test.md · esc to cancel\n'],
  ['a permission prompt', '\n Do you want to proceed?\n ❯ 1. Yes\n   2. No\n tab to amend · ctrl+x r to report unwanted prompt · esc to cancel\n'],
  ['the submit screen of two questions', '\n  Size:    Small\n  Colour:  Red\n  ❯ 1. Submit answers\n    2. Cancel\n  ↑/↓ to navigate · ←/→ to switch · enter to select · esc to cancel\n'],
];

for (const [name, screen] of FOOTERS) {
  test(`B: Herdr says idle but ${name} is on screen: nothing is sent, and no key is typed either`, async (t) => {
    const lab = start();
    t.after(lab.tree.cleanup);
    lab.herdr.screen = screen;
    await assert.rejects(lab.api.sendPrompt({ session_id: SESSION, text: 'yes, go ahead' }, { confirm: true }), (error) => error.code === 'agent_blocked' && error.status === 409 && /nothing was sent/.test(error.message));
    assert.equal(lab.herdr.keys().length, 0, 'no clearing key');
    assert.equal(lab.herdr.prompts().length, 0, 'no prompt');
    assert.equal(lab.herdr.reads().length, 1);
    assert.deepEqual(lab.herdr.reads()[0].args, ['--session', 'work', 'agent', 'read', 'w1:p1', '--source', 'visible']);
    // The drain and the board's composer are refused the same way: the screen is read inside the send, not by the page's route.
    await assert.rejects(lab.api.sendPrompt({ session_id: SESSION, text: 'yes, go ahead' }), (error) => error.code === 'agent_blocked');
    assert.equal(lab.herdr.prompts().length, 0);
    // And once the prompt is answered the same message goes.
    lab.herdr.screen = '\n  ❯ \n  ? for shortcuts\n';
    const sent = await lab.api.sendPrompt({ session_id: SESSION, text: 'yes, go ahead' });
    assert.equal(sent.label, 'notebook-dev');
    assert.equal(lab.herdr.prompts().length, 1);
  });
}

test('B: the screen is read before the first clearing key', async (t) => {
  const lab = start();
  t.after(lab.tree.cleanup);
  await lab.api.sendPrompt({ session_id: SESSION, text: 'hello' });
  const agent = lab.herdr.calls.filter((call) => call.args[2] === 'agent').map((call) => call.args[3]);
  assert.equal(agent[0], 'read');
  assert.equal(agent.filter((verb) => verb === 'send-keys').length, 25);
  assert.equal(agent[agent.length - 1], 'prompt');
});

test('B: words about the footer, an old footer high up, an empty screen and a screen Herdr will not show do not stop a send', async (t) => {
  const lab = start();
  t.after(lab.tree.cleanup);
  const screens = [
    '\n  ⏺ The footer says "Enter to select" and then "Enter to confirm", so I wait.\n\n  ❯ \n',
    '\n  Enter to select · ↑/↓ to navigate · Esc to cancel\n' + Array.from({ length: 12 }, (_, i) => `  line ${i + 1} of the reply\n`).join('') + '  ❯ \n',
    '',
    '\n\n\n',
    // A reply that ends with a footer's last words still has the input box and the mode line under it.
    '\n  ⏺ Press Esc to cancel\n\n  ──────────\n  ❯ \n  ──────────\n  ⏸ manual mode on\n',
    '\n  ⏺ Working. (esc to interrupt)\n  ❯ \n  ? for shortcuts\n',
  ];
  for (const screen of screens) {
    lab.herdr.screen = screen;
    await lab.api.sendPrompt({ session_id: SESSION, text: 'go on' });
  }
  lab.herdr.readFails = true;
  await lab.api.sendPrompt({ session_id: SESSION, text: 'go on' });
  assert.equal(lab.herdr.prompts().length, screens.length + 1);
});

test('B: the rules read on plain data', () => {
  assert.equal(sendConfirm.choiceOnScreen('  Enter to select · ↑/↓ to navigate · Esc to cancel'), true);
  assert.equal(sendConfirm.choiceOnScreen('  ↑/↓ to navigate · Enter to select · Esc to cancel'), true);
  assert.equal(sendConfirm.choiceOnScreen('  Enter to confirm · Esc to cancel'), true);
  assert.equal(sendConfirm.choiceOnScreen('  Press Enter to select the option you want and then check it.'), false);
  assert.equal(sendConfirm.choiceOnScreen(''), false);
  assert.equal(sendConfirm.choiceOnScreen('  ↑/↓ to navigate · space to toggle · esc to cancel'), true);
  assert.equal(sendConfirm.choiceOnScreen('  space to toggle · esc to\n  cancel\n\n'), true);
  assert.equal(sendConfirm.choiceOnScreen('  esc to cancel\n  ❯ \n  ? for shortcuts'), false);
  assert.deepEqual(sendConfirm.keptScreen('a\n\n  \nb  \n' + 'x'.repeat(200)), ['a', 'b', 'x'.repeat(160) + '…']);
  assert.equal(sendConfirm.keptScreen(Array.from({ length: 30 }, (_, i) => 'line ' + i).join('\n')).length, 12);
});
