'use strict';

// The Context tab's account switch bar, through the page's whole script in the stand-in browser (page-harness.js): the picker, the button,
// what the page sends (references and an account name, nothing else), what it copies (the server's lines, unchanged) and what it says.
// Every answer is made up. The page builds no command: the server checks the live panes, asks the tool's read-only preview and answers.

const test = require('node:test');
const assert = require('node:assert/strict');
const { bootPage, html } = require('./page-harness');

const ROW = (extra) => ({ id: 'a1b2c3d4', map: 'alpha agent', kind: 'session', percent: 42, tokens: 84000, estimated: false, busy: 'idle', age_s: 20, herdr_session: 'lab', pane_id: 'p1', title: 'alpha', tab_label: 'alpha', ...extra });
const GAUGE = {
  thresholds: { warn: 70, high: 85 },
  rows: [ROW(), ROW({ id: 'b2c3d4e5', map: 'beta agent', busy: 'busy', pane_id: 'p2', title: 'beta', tab_label: 'beta' }), ROW({ id: 'c3d4e5f6', map: 'ship-one', kind: 'ship', pane_id: 'p3', title: 'gamma', tab_label: 'gamma' })],
};
const LEADER = { workspace: 'leader-space', rows: [], unexpected: [] };
const ACCOUNTS = { accounts: [{ name: 'work', kind: 'work' }, { name: 'personal', kind: 'personal' }], error: null };
const COMMAND = 'python3 /tools/claude-account-switch.py 11111111-1111-4111-8111-111111111111 --to personal --execute';
const KEY = (pane, id) => `lab|${pane}|${id}`;
const ALPHA = KEY('p1', 'a1b2c3d4');
const BETA = KEY('p2', 'b2c3d4e5');
const GAMMA = KEY('p3', 'c3d4e5f6');

async function contextPage(extra = {}) {
  const lab = await bootPage({ routes: {
    'context-gauge': GAUGE,
    'leader-space': LEADER,
    'account-switch-accounts': ACCOUNTS,
    'plan-usage': { read_at: null, accounts: [] },
    'codex-credits': { __error: { status: 502, code: 'codex_unavailable', message: 'not in this test' } },
    ...extra,
  } });
  lab.page.state.view = 'context';
  await lab.page.refreshAll();
  const section = () => lab.elements.get('#context-section').htmlText;
  const bar = () => (section().match(/<div class="panel-actions switch-bar"[\s\S]*?<\/div>(?=<div class="tab-meta")/) || [''])[0];
  const button = () => (bar().match(/<button[^>]*id="switch-copy"[^>]*>[\s\S]*?<\/button>/) || [''])[0];
  const tick = (...keys) => { for (const key of keys) lab.page.context.picked.set(key, true); lab.page.renderContext(); };
  const note = () => ((bar().match(/id="switch-note"[^>]*>([\s\S]*?)<\/span>/) || [])[1] || '').replace(/&#39;/g, "'");
  return { ...lab, section, bar, button, tick, note };
}

test('the bar lists the accounts with their kinds, and the button stays off until a session is ticked and an account is chosen', async () => {
  const lab = await contextPage();
  assert.match(lab.bar(), /<select id="switch-to"/);
  assert.match(lab.bar(), /<option value="work" >work \(work\)<\/option><option value="personal" >personal \(personal\)<\/option>/);
  assert.match(lab.button(), /disabled/);
  assert.match(lab.button(), />Copy account switch command for 0 sessions</);
  lab.tick(ALPHA);
  assert.match(lab.button(), /disabled/, 'a session is ticked but no account is chosen');
  lab.page.context.switchTo = 'personal';
  lab.page.renderContext();
  assert.doesNotMatch(lab.button(), /disabled/);
  assert.match(lab.button(), />Copy account switch command for 1 session</);
  assert.match(lab.bar(), /<option value="personal" selected>/, 'the chosen account stays chosen when the table is drawn again');
});

test('an account chosen and then missing from a fresh read is dropped, so the button never names an account the server would refuse', async () => {
  let listed = ACCOUNTS;
  const lab = await contextPage({ 'account-switch-accounts': () => listed });
  lab.page.context.switchTo = 'personal';
  lab.tick(ALPHA);
  assert.doesNotMatch(lab.button(), /disabled/);
  await lab.page.refreshAll();
  assert.equal(lab.page.context.switchTo, 'personal', 'a map that still lists it keeps the choice');
  listed = { accounts: [{ name: 'work', kind: 'work' }], error: null };
  await lab.page.refreshAll();
  assert.equal(lab.page.context.switchTo, '', 'a map that no longer lists it clears the choice');
  assert.match(lab.button(), /disabled/);
});

test('a ticked firstmate session is left out with the reason, and a busy ordinary session is allowed', async () => {
  const lab = await contextPage();
  lab.tick(ALPHA, BETA, GAMMA);
  lab.page.context.switchTo = 'personal';
  lab.page.renderContext();
  assert.match(lab.button(), />Copy account switch command for 2 sessions</, 'alpha (idle) and beta (busy); the ship row is not ordinary');
  assert.match(lab.note(), /Not included: gamma \(a firstmate session: use the command line with --fm-home\)\./);
  assert.deepEqual([...lab.page.switchPlan(lab.page.contextRows().rows, lab.page.context.picked).refs].sort(), [ALPHA, BETA].sort());
});

test('pressing the button sends the references and the account name only, copies the server\'s lines unchanged and says what was found', async () => {
  const asked = [];
  const lab = await contextPage({
    'account-switch-command': (params) => {
      asked.push(params);
      return {
        ready: [{ label: '', herdr_session: 'lab', pane_id: 'p1', id: 'a1b2c3d4', from: 'personal-2', to: 'personal', state: 'ready', files: 4, bytes: 123456 }],
        skipped: [{ label: 'p2', state: "Refused: 'work' is a work account and 'personal' is a personal one." }],
        command: COMMAND,
      };
    },
  });
  lab.tick(ALPHA, BETA);
  lab.page.context.switchTo = 'personal';
  await lab.page.copySwitch();
  assert.deepEqual(asked, [{ panes: [ALPHA, BETA], to: 'personal' }], 'references and an account name, no text, no flag, no command');
  assert.deepEqual(lab.copied, [COMMAND], 'the line is copied as the server built it');
  assert.match(lab.note(), /alpha: personal-2 to personal, 4 files, 123 KB/);
  assert.match(lab.note(), /p2: not switched \(Refused: &#39;work&#39; is a work account|p2: not switched \(Refused: 'work' is a work account/);
  assert.equal(lab.page.context.switchBusy, false);
  assert.doesNotMatch(lab.button(), /disabled/, 'the button is on again once the answer is in');
});

test('a session that is already switched is reported as up to date and still has its line', async () => {
  const lab = await contextPage({
    'account-switch-command': { ready: [{ label: '', herdr_session: 'lab', pane_id: 'p1', id: 'a1b2c3d4', from: 'personal-2', to: 'personal', state: 'up_to_date', files: 4, bytes: 0 }], skipped: [], command: COMMAND },
  });
  lab.tick(ALPHA);
  lab.page.context.switchTo = 'personal';
  await lab.page.copySwitch();
  assert.match(lab.note(), /alpha: already up to date in personal/);
  assert.deepEqual(lab.copied, [COMMAND]);
});

test('when nothing can be switched nothing is copied and the reasons stay under the button', async () => {
  const lab = await contextPage({ 'account-switch-command': { ready: [], skipped: [{ label: 'p1', state: 'could not be checked' }], command: null } });
  lab.tick(ALPHA);
  lab.page.context.switchTo = 'personal';
  await lab.page.copySwitch();
  assert.deepEqual(lab.copied, []);
  assert.match(lab.note(), /p1: not switched \(could not be checked\)/);
});

test('a failed request is said under the button and copies nothing; a server that does not know the action is told to restart', async () => {
  const lab = await contextPage({ 'account-switch-command': { __error: { status: 409, code: 'unknown_account', message: 'That account is not in the account map.' } } });
  lab.tick(ALPHA);
  lab.page.context.switchTo = 'personal';
  await lab.page.copySwitch();
  assert.deepEqual(lab.copied, []);
  assert.match(lab.note(), /That account is not in the account map\./);
  const old = await contextPage({ 'account-switch-command': { __error: { status: 400, code: 'unknown_action', message: 'Unknown action.' } } });
  old.tick(ALPHA);
  old.page.context.switchTo = 'personal';
  await old.page.copySwitch();
  assert.match(old.note(), /organizer server is older than this page/);
});

test('an unreadable account map turns the switch off with the reason and the file to write; a missing action says to restart the server', async () => {
  const broken = await contextPage({ 'account-switch-accounts': { accounts: [], error: 'There is no account map at ~/.config/conn/claude-accounts.json; setup/herdr/README.md shows how to write it.', max_sessions: 16 } });
  assert.match(broken.bar(), /<select id="switch-to"[^>]*disabled/);
  assert.match(broken.note(), /^Account switching is off: There is no account map at ~\/\.config\/conn\/claude-accounts\.json; setup\/herdr\/README\.md shows how to write it\.$/, 'the tool\'s own sentence, whole');
  assert.match(broken.bar(), /class="tab-meta switch-error" id="switch-note"/, 'a failure is drawn in the error colour');
  broken.tick(ALPHA);
  broken.page.context.switchTo = 'personal';
  broken.page.renderContext();
  assert.match(broken.button(), /disabled/);
  const stale = await contextPage({ 'account-switch-accounts': { __error: { status: 400, code: 'unknown_action', message: 'Unknown action.' } } });
  assert.match(stale.bar(), /<select id="switch-to"[^>]*disabled/);
  assert.match(stale.note(), /organizer server is older than this page/);
  const empty = await contextPage({ 'account-switch-accounts': { accounts: [], error: null } });
  assert.match(empty.note(), /lists no account/);
});

test('the tool\'s whole sentence is shown for a map other users can write, with the command that fixes it', async () => {
  const lab = await contextPage({ 'account-switch-accounts': { accounts: [], error: 'The account map ~/.config/conn/claude-accounts.json can be written by other users. Run: chmod go-w ~/.config/conn/claude-accounts.json' } });
  assert.match(lab.note(), /can be written by other users\. Run: chmod go-w ~\/\.config\/conn\/claude-accounts\.json$/);
});

test('a pane that had /clear typed and that Herdr still reports under the old session is not offered, whether or not the mark was dismissed', async () => {
  const marked = ROW({ id: 'd4e5f6a7', pane_id: 'p4', title: 'delta', tab_label: 'delta', cleared_at: '2026-12-15T01:00:00.000Z', cleared_run: 'handoff-20261215-010000-aaaaaa', still_old_id: true });
  const lab = await contextPage({ 'context-gauge': { ...GAUGE, rows: [...GAUGE.rows, marked] } });
  const key = KEY('p4', 'd4e5f6a7');
  lab.tick(ALPHA, key);
  lab.page.context.switchTo = 'personal';
  lab.page.context.dismissed.add(`handoff-20261215-010000-aaaaaa|p4|d4e5f6a7`);
  lab.page.renderContext();
  assert.deepEqual([...lab.page.switchPlan(lab.page.contextRows().rows, lab.page.context.picked).refs], [ALPHA]);
  assert.match(lab.note(), /Not included: delta \(cleared \d\d:\d\d, Herdr still reports the old session\)\./);
  assert.match(lab.button(), />Copy account switch command for 1 session</);
});

test('more sessions than the server takes at once turn the button off and say the number, which the server told the page', async () => {
  const lab = await contextPage({ 'account-switch-accounts': { accounts: ACCOUNTS.accounts, error: null, max_sessions: 1 } });
  lab.page.context.switchTo = 'personal';
  lab.tick(ALPHA);
  assert.doesNotMatch(lab.button(), /disabled/, 'one is within the limit');
  lab.tick(ALPHA, BETA);
  assert.match(lab.button(), /disabled/);
  assert.match(lab.note(), /Switch at most 1 sessions at a time: untick some\./);
  lab.page.context.switchResult = null;
  await lab.page.copySwitch();
  assert.equal(lab.calls.filter((call) => call.action === 'account-switch-command').length, 0, 'nothing is sent for a pick over the limit');
});

test('a skipped session is named as the table names it, and the reminder to stop the old agent stays after the result', async () => {
  const lab = await contextPage({
    'account-switch-command': {
      ready: [{ label: '', herdr_session: 'lab', pane_id: 'p1', id: 'a1b2c3d4', from: 'personal-2', to: 'personal', state: 'ready', files: 1, bytes: 10 }],
      skipped: [{ label: 'p2', herdr_session: 'lab', pane_id: 'p2', id: 'b2c3d4e5', state: 'Refused: a work account' }],
      command: COMMAND,
    },
  });
  lab.tick(ALPHA, BETA);
  lab.page.context.switchTo = 'personal';
  await lab.page.copySwitch();
  assert.match(lab.note(), /beta: not switched \(Refused: a work account\)/, 'the tab name, not the pane id');
  assert.doesNotMatch(lab.note(), /p2: not switched/);
  assert.match(lab.note(), /Stop the old agent before you run the copied command/, 'the reminder is still there once the command is copied');
  assert.match(lab.note(), /alpha: personal-2 to personal, 1 file, 10 bytes/);
  const nothing = await contextPage({ 'account-switch-command': { ready: [], skipped: [{ label: 'p1', herdr_session: 'lab', pane_id: 'p1', id: 'a1b2c3d4', state: 'could not be checked' }], command: null } });
  nothing.tick(ALPHA);
  nothing.page.context.switchTo = 'personal';
  await nothing.page.copySwitch();
  assert.doesNotMatch(nothing.note(), /Stop the old agent before you run the copied command: a copy/, 'no command was copied, so no reminder about running it');
});

test('the sessions table and the other buttons are not touched when the account map cannot be read', async () => {
  const lab = await contextPage({ 'account-switch-accounts': { __error: { status: 502, code: 'switch_unavailable', message: 'The account switch tool did not answer.' } } });
  assert.match(lab.section(), /alpha agent/);
  assert.match(lab.section(), /id="handoff-copy"/);
  assert.match(lab.section(), /id="restart-copy"/);
  assert.match(lab.note(), /Account switching is unavailable: The account switch tool did not answer\./);
});

test('the compact view keeps the bar', async () => {
  const lab = await contextPage();
  lab.page.context.compact = true;
  lab.page.renderContext();
  assert.match(lab.bar(), /id="switch-copy"/);
});

test('a ready session shows the server-built chain command to copy, as text, and the page types nothing', async () => {
  const line = 'python3 /fixture/tools/workspace-organizer.py --session lab switch-restart --pane p1:a1b2c3d4 --to personal';
  const lab = await contextPage({
    'account-switch-command': {
      ready: [{ label: '', herdr_session: 'lab', pane_id: 'p1', id: 'a1b2c3d4', from: 'personal-2', to: 'personal', state: 'ready', files: 1, bytes: 10, next_step: line }],
      skipped: [],
      command: COMMAND,
    },
  });
  lab.tick(ALPHA);
  lab.page.context.switchTo = 'personal';
  await lab.page.copySwitch();
  assert.match(lab.note(), /Or do it all in one gated step/);
  assert.ok(lab.note().includes(`<code class="switch-chain">${line}</code>`), 'the line is shown to copy, escaped as text');
  assert.match(lab.note(), /alpha: <code/, 'named as the table names the session');
});

test('the page assembles no command, flag or path for the switch: it only sends references and the account name', () => {
  const whole = html.slice(html.indexOf('// ---- Context view'), html.indexOf('// ---- Snapshot-backed views'));
  const view = whole.split('\n').filter((line) => !line.trim().startsWith('//')).join('\n'); // the comments name the tool; the code must not
  assert.match(view, /api\.run\('account-switch-command', \{ panes: refs, to: context\.switchTo \}\)/);
  assert.match(view, /api\.run\('account-switch-accounts'\)/);
  assert.equal(/--execute|--to\b|--from\b|claude-account-switch|python3|CLAUDE_CONFIG_DIR/.test(view), false, 'every part of the command comes from the server');
  assert.equal(/\bpane send-text|send-keys|agent prompt/.test(view), false, 'the page types nothing into a pane');
  assert.match(view, /switchBusy = true; context\.switchResult = null; renderContext\(\);/, 'the button is off while the server checks');
});
