'use strict';

// The Context tab's Switch now button, through the page's whole script in the stand-in browser (page-harness.js): the preview, what the confirm
// says, what the press sends, the progress of a run, a failure with its resume line, and the states that turn the button off. Every answer is made up.

const test = require('node:test');
const assert = require('node:assert/strict');
const { bootPage } = require('./page-harness');

const ROW = (extra) => ({ id: 'a1b2c3d4', map: 'alpha agent', kind: 'session', percent: 42, tokens: 84000, estimated: false, busy: 'idle', age_s: 20, herdr_session: 'lab', pane_id: 'w1:p1', title: 'alpha', tab_label: 'fix button', space_label: 'conn', ...extra });
const GAUGE = {
  thresholds: { warn: 70, high: 85 },
  rows: [ROW(), ROW({ id: 'b2c3d4e5', map: 'beta agent', pane_id: 'w1:p2', tab_label: 'week plan', space_label: 'notes' }), ROW({ id: 'c3d4e5f6', map: 'ship-one', kind: 'ship', pane_id: 'w1:p3', tab_label: 'ship', space_label: 'fleet' })],
};
const ALPHA = 'lab|w1:p1|a1b2c3d4';
const BETA = 'lab|w1:p2|b2c3d4e5';
const GAMMA = 'lab|w1:p3|c3d4e5f6';
const PREVIEW = {
  plan: 'p0123456789abcdef01234567', to: 'personal', kit_adds: ['the handoff skill'], kit_undo: 'python3 /tools/claude-account-kit.py undo --account personal --go',
  rows: [
    { herdr_session: 'lab', pane_id: 'w1:p1', id: 'a1b2c3d4', label: 'conn / fix button', action: 'switch', from: 'work', files: 3, bytes: 1200000, limit_menu: false, fm_home_unreadable: false, way: 'handoff', draft: true, copy_problem: 'the target holds a longer copy', options: ['--model', '--permission-mode'], options_left_out: ['--unknown-thing'], options_unreadable: false },
    { herdr_session: 'lab', pane_id: 'w1:p2', id: 'b2c3d4e5', label: 'notes / week plan', action: 'skip', why: 'notes / week plan has the focus', fix: 'Focus another pane in Herdr, then preview again.' },
  ],
};
const SESSION = (label, state, extra = {}) => ({ herdr_session: 'lab', pane_id: 'w1:p1', id: 'a1b2c3d4', label, confirmed: true, state, step: null, why: '', typed: [], resume: [], ...extra });
const JOB = (state, sessions, extra = {}) => ({ job: { id: 'switch-20261223T000000Z-abcdef', to: 'personal', created: '2026-12-23T00:00:00.000Z', finished_at: null, state, sessions, kit_added: [], ...extra } });

async function contextPage(extra = {}, storage) {
  const routes = {
    'context-gauge': GAUGE,
    'leader-space': { workspace: 'leader-space', rows: [], unexpected: [] },
    'account-switch-accounts': { accounts: [{ name: 'work', kind: 'work' }, { name: 'personal', kind: 'personal' }], error: null },
    'account-switch-status': { job: null },
    'account-switch-preview': PREVIEW,
    'account-switch-run': { job: 'switch-20261223T000000Z-abcdef' },
    'plan-usage': { read_at: null, accounts: [] },
    'codex-credits': { __error: { status: 502, code: 'codex_unavailable', message: 'not in this test' } },
    ...extra,
  };
  const lab = await bootPage({ routes, storage });
  lab.page.state.view = 'context';
  await lab.page.refreshAll();
  const section = () => lab.elements.get('#context-section').htmlText;
  const plain = (markup) => markup.replace(/<[^>]+>/g, ' ').replace(/&#39;/g, "'").replace(/&amp;/g, '&').replace(/\s+/g, ' ').trim();
  const box = (id) => { const at = section().indexOf(`id="${id}"`); return at < 0 ? '' : section().slice(section().lastIndexOf('<div', at), section().indexOf('<div class="tab-meta" style="margin-top:12px">Amber')); };
  const button = () => (section().match(/<button[^>]*id="switch-now"[^>]*>[\s\S]*?<\/button>/) || [''])[0];
  const tick = (...keys) => { for (const key of keys) lab.page.context.picked.set(key, true); lab.page.context.switchTo = 'personal'; lab.page.renderContext(); };
  const asked = (action) => lab.calls.filter((call) => call.action === action);
  return { ...lab, routes, section, plain, box, button, tick, asked };
}

test('Switch now is off until a session is ticked and an account chosen, and a press only asks for a preview', async () => {
  const lab = await contextPage();
  assert.match(lab.button(), /disabled/);
  lab.tick(ALPHA, BETA, GAMMA);
  assert.doesNotMatch(lab.button(), /disabled/);
  assert.match(lab.button(), />Switch 2 sessions now</, 'the firstmate session is not counted');
  await lab.page.previewSwitch();
  assert.deepEqual(lab.asked('account-switch-preview')[0].params, { panes: [ALPHA, BETA, GAMMA], to: 'personal' }, 'a ticked firstmate session is asked about too, so it is listed as skipped');
  assert.equal(lab.asked('account-switch-run').length, 0, 'nothing is started by a preview');
});

test('the confirm names every session by space / tab and the target, and says what a yes does and shares', async () => {
  const lab = await contextPage();
  lab.tick(ALPHA, BETA, GAMMA);
  await lab.page.previewSwitch();
  const text = lab.plain(lab.box('switch-confirm'));
  for (const words of [
    'Switch 1 session to personal?',
    'conn / fix button work to personal: a handoff, then a fresh Claude.',
    'Launch options carried over: --model, --permission-mode.',
    'Launch options not carried over: --unknown-thing.',
    'If work cannot answer, this session cannot be copied, so it is left running: the target holds a longer copy',
    'The draft in its input box is carried over, not sent.',
    'Not switched',
    'notes / week plan skipped Notes / week plan has the focus. Focus another pane in Herdr, then preview again.',
    'fleet / ship skipped A firstmate session: use the command line with --fm-home.',
    'For each one the old agent stops and its background tasks die. Normally a handoff is written on its old account first, and a fresh Claude on personal reads it.',
    'If the old account cannot answer, the whole session is copied to personal, resumed there, then handed off and cleared there.',
    'takes several minutes per session',
    'Leave its pane alone until it is done',
    'The conversation history of this session is shared with the account personal:',
    'the handoff is written from it, and a session that has to be copied takes all of it.',
    'It also adds the handoff skill to the account personal.',
    'python3 /tools/claude-account-kit.py undo --account personal --go',
  ]) assert.ok(text.includes(words), `${words}\n---\n${text}`);
  assert.equal(/w1:p\d/.test(text), false, 'no pane address is shown as a name');
  assert.match(lab.box('switch-confirm'), /id="switch-go" >Switch 1 session to personal<\/button><button type="button" id="switch-cancel">Cancel/);
});

test('a session on the usage-limit menu is said to be copied, with what it takes', async () => {
  const lab = await contextPage({ 'account-switch-preview': { ...PREVIEW, rows: [{ ...PREVIEW.rows[0], way: 'copy', limit_menu: true, draft: false }] } });
  lab.tick(ALPHA);
  await lab.page.previewSwitch();
  const text = lab.plain(lab.box('switch-confirm'));
  assert.ok(text.includes('conn / fix button work to personal: the session is copied (3 files, 1.2 MB), resumed there, then handed off and cleared there, because the old account cannot answer.'), text);
  assert.ok(text.includes('Its usage-limit menu is open: Esc closes it first.'), text);
  assert.ok(text.includes('Launch options carried over: --model, --permission-mode.'), text);
  assert.doesNotMatch(text, /draft in its input box is carried|left running/);
});

test('a stopped session offers each thing to copy with its own button, and a line with nothing to copy has none', async () => {
  const resume = [
    { say: 'Run this at a shell prompt.', copy: 'CLAUDE_CONFIG_DIR=/made/up claude', where: 'shell' },
    { say: 'Then type this into it.', copy: 'Read /made/up/handoff.md and continue.', where: 'claude' },
    { say: 'The fresh Claude was sent its handoff. Look at the pane.', copy: null, where: 'claude' },
  ];
  const lab = await contextPage({ 'account-switch-status': JOB('finished', [SESSION('conn / fix button', 'needs_you', { resume })]) });
  const box = lab.box('switch-job');
  assert.match(box, /data-switch-resume="0:0">Copy command</);
  assert.match(box, /data-switch-resume="0:1">Copy message</);
  assert.doesNotMatch(box, /data-switch-resume="0:2"/);
  await lab.page.copyResume('0:1');
  assert.deepEqual(lab.copied, ['Read /made/up/handoff.md and continue.']);
});

test('every confirmed session is counted: one the run skipped, or a draft left behind, is no green success', async () => {
  const lab = await contextPage({ 'account-switch-status': JOB('finished', [
    SESSION('conn / fix button', 'switched'),
    SESSION('notes / week plan', 'skipped', { why: 'it has the focus' }),
    SESSION('fleet / ship', 'skipped', { confirmed: false, why: 'a firstmate session' }),
  ], { finished_at: '2026-12-23T00:05:00.000Z' }) });
  const text = lab.plain(lab.box('switch-job'));
  assert.ok(text.includes('1 of 2 sessions switched to personal'), text);
  assert.ok(text.includes('notes / week plan skipped It has the focus. Nothing was typed into the pane.'), text);
  assert.ok(!text.includes('a firstmate session. Nothing was typed'), text);
  assert.match(lab.box('switch-job'), /class="confirm-box warn switch-panel" id="switch-job"/);
  lab.routes['account-switch-status'] = JOB('finished', [SESSION('conn / fix button', 'switched', { draft_left: true, why: 'Its draft was not pasted back. It is saved under "draft" in state/x.json.' })]);
  await lab.page.fetchSwitch();
  assert.match(lab.box('switch-job'), /class="confirm-box warn switch-panel"/);
  assert.match(lab.plain(lab.box('switch-job')), /1 of 1 session switched to personal.*Its draft was not pasted back/);
});

test('a poll draws only when something changed, and only the run\'s own box while it goes on', async () => {
  const running = (step) => JOB('running', [SESSION('conn / fix button', 'switching', { step })]);
  const lab = await contextPage({ 'account-switch-status': running('stopping the old agent') });
  const section = lab.elements.get('#context-section');
  section.innerHTML = 'untouched';
  await lab.page.fetchSwitch();
  assert.equal(section.htmlText, 'untouched', 'the same answer draws nothing');
  lab.routes['account-switch-status'] = running('starting a fresh Claude');
  await lab.page.fetchSwitch();
  assert.equal(section.htmlText, 'untouched', 'a new step draws the box only');
  assert.match(lab.elements.get('#switch-job-box').htmlText, /Starting a fresh Claude/);
  lab.routes['account-switch-status'] = JOB('finished', [SESSION('conn / fix button', 'switched')]);
  await lab.page.fetchSwitch();
  assert.notEqual(section.htmlText, 'untouched', 'the end draws the tab, so the button comes back');
});

test('a failed status read says so, and the line goes when a later read works, while the run goes on', async () => {
  const running = (step) => JOB('running', [SESSION('conn / fix button', 'switching', { step })]);
  const lab = await contextPage({ 'account-switch-status': running('stopping the old agent') });
  lab.routes['account-switch-status'] = { __error: { status: 502, code: 'server_error', message: 'the server did not answer' } };
  await lab.page.fetchSwitch();
  assert.match(lab.section(), /progress could not be read/);
  lab.routes['account-switch-status'] = running('starting a fresh Claude');
  await lab.page.fetchSwitch();
  assert.doesNotMatch(lab.section(), /progress could not be read/);
});

test('a session that stops before the old agent did offers its handoff to copy as a path', async () => {
  const lab = await contextPage({ 'account-switch-status': JOB('finished', [SESSION('conn / fix button', 'needs_you', { resume: [{ say: 'Nothing was stopped.', copy: '/made/up/handoff.md', where: 'file' }] })]) });
  assert.match(lab.box('switch-job'), /data-switch-resume="0:0">Copy path</);
  await lab.page.copyResume('0:0');
  assert.deepEqual(lab.copied, ['/made/up/handoff.md']);
});

test('a refused press still reads what is running, so a run started elsewhere shows', async () => {
  const lab = await contextPage({ 'account-switch-run': { __error: { status: 409, code: 'switch_running', message: 'A switch is already running. Wait for it to end.' } } });
  lab.tick(ALPHA);
  await lab.page.previewSwitch();
  lab.routes['account-switch-status'] = JOB('running', [SESSION('notes / week plan', 'switching', { step: 'asking for a handoff' })]);
  await lab.page.startSwitch();
  assert.match(lab.section(), /A switch is already running\. Wait for it to end\./);
  assert.match(lab.plain(lab.box('switch-job')), /Switching 1 session to personal: 0 done/);
});

test('a preview with nothing to switch offers only Close; a changed tick or account drops the preview', async () => {
  const lab = await contextPage({ 'account-switch-preview': { ...PREVIEW, plan: null, kit_adds: [], kit_undo: null, rows: [PREVIEW.rows[1]] } });
  lab.tick(BETA);
  await lab.page.previewSwitch();
  assert.match(lab.plain(lab.box('switch-confirm')), /No ticked session can be switched to personal\. Nothing was typed\./);
  assert.doesNotMatch(lab.section(), /id="switch-go"/);
  lab.routes['account-switch-preview'] = async () => { lab.page.context.picked.set(ALPHA, true); return PREVIEW; };
  lab.page.context.switchPreview = null;
  await lab.page.previewSwitch();
  assert.equal(lab.page.context.switchPreview, null, 'an answer for ticks that changed meanwhile is not shown');
});

test('the press sends the plan, the account and the previewed sessions, clears their ticks and shows the run', async () => {
  const lab = await contextPage();
  lab.tick(ALPHA, BETA);
  await lab.page.previewSwitch();
  lab.routes['account-switch-status'] = JOB('running', [
    SESSION('conn / fix button', 'switching', { step: 'stopping the old agent', typed: ['/exit'] }),
    SESSION('notes / week plan', 'skipped', { confirmed: false, why: 'it has the focus', fix: 'Focus another pane in Herdr, then preview again.' }),
  ]);
  await lab.page.startSwitch();
  assert.deepEqual(lab.asked('account-switch-run')[0].params, { plan: PREVIEW.plan, to: 'personal', sessions: [ALPHA] });
  assert.equal(lab.page.context.picked.get(ALPHA), undefined, 'a switched session does not stay ticked');
  assert.equal(lab.page.context.picked.get(BETA), true);
  const text = lab.plain(lab.box('switch-job'));
  for (const words of ['Switching 1 session to personal: 0 done', 'conn / fix button switching Stopping the old agent.', 'Typed into the pane so far: /exit.', 'Leave these panes alone until it is done', 'restart the organizer server']) assert.ok(text.includes(words), `${words}\n---\n${text}`);
  assert.doesNotMatch(lab.section(), /id="switch-dismiss"/);
  lab.tick(ALPHA);
  assert.match(lab.button(), /disabled/, 'one run at a time');
  assert.match(lab.button(), />A switch is running</);
});

test('a failed session shows where it stopped, why, what was typed and a resume line that copies; a finished run can be dismissed', async () => {
  const line = 'CLAUDE_CONFIG_DIR=/made/up claude --resume 11111111-1111-4111-8111-111111111111';
  const lab = await contextPage({ 'account-switch-status': JOB('finished', [
    SESSION('conn / fix button', 'switched', { typed: ['/exit', 'the resume message'] }),
    SESSION('notes / week plan', 'needs_you', { step: 'waiting for it to come up', why: 'it waits at a dialog', typed: ['/exit', 'the command that resumes it'], resume: [{ say: 'Look at the pane first.', copy: line, where: 'shell' }] }),
  ], { finished_at: '2026-12-23T00:05:00.000Z', kit_added: ['handoff'] }) });
  const text = lab.plain(lab.box('switch-job'));
  for (const words of ['1 of 2 sessions switched to personal', 'conn / fix button switched', 'notes / week plan needs you Stopped at: waiting for it to come up. It waits at a dialog.', 'Typed into the pane so far: /exit, the command that resumes it.', 'Look at the pane first.', line, 'Added to the account personal: handoff.']) assert.ok(text.includes(words), `${words}\n---\n${text}`);
  assert.match(lab.box('switch-job'), /data-switch-resume="1:0">Copy command</);
  await lab.page.copyResume('1:0');
  assert.deepEqual(lab.copied, [line]);
  lab.page.dismissSwitch();
  assert.doesNotMatch(lab.section(), /id="switch-job"/);
});

test('a session with a firstmate home is warned about in the confirm', async () => {
  const lab = await contextPage({ 'account-switch-preview': { ...PREVIEW, rows: [{ ...PREVIEW.rows[0], fm_home_set: true }] } });
  lab.tick(ALPHA);
  await lab.page.previewSwitch();
  assert.ok(lab.plain(lab.box('switch-confirm')).includes('It runs with a firstmate home. If it is a firstmate session, do not switch it here.'), lab.plain(lab.box('switch-confirm')));
});

test('what an earlier run left is listed under the new one, keeps it from looking all done, and stays away once dismissed', async () => {
  const stored = new Map();
  const storage = { getItem: (key) => stored.get(key) ?? null, setItem: (key, value) => { stored.set(key, String(value)); }, removeItem: (key) => { stored.delete(key); } };
  const left = SESSION('notes / week plan', 'needs_you', { confirmed: false, earlier: 'switch-20261223T000000Z-abcdef', why: 'Left from an earlier run to personal.', resume: [{ say: 'Look at the pane first.', copy: 'claude --resume made-up', where: 'shell' }] });
  const later = (id) => JOB('finished', [SESSION('conn / fix button', 'switched'), left], { id, finished_at: '2026-12-23T00:09:00.000Z' });
  const lab = await contextPage({ 'account-switch-status': later('switch-20261223T000500Z-abcdef') }, storage);
  const text = lab.plain(lab.box('switch-job'));
  assert.ok(text.includes('1 of 1 session switched to personal'), text);
  assert.ok(text.includes('Left from an earlier run to personal.'), text);
  assert.match(lab.box('switch-job'), /class="confirm-box warn switch-panel" id="switch-job"/);
  await lab.page.copyResume('1:0');
  assert.deepEqual(lab.copied, ['claude --resume made-up']);
  lab.page.dismissSwitch();
  lab.routes['account-switch-status'] = later('switch-20261223T001000Z-abcdef');
  await lab.page.fetchSwitch();
  assert.doesNotMatch(lab.plain(lab.box('switch-job')), /earlier run/);
  assert.match(lab.box('switch-job'), /class="result-box switch-panel" id="switch-job"/);
});

test('a session that failed before anything was typed says so, and a run that stopped says that', async () => {
  const lab = await contextPage({ 'account-switch-status': JOB('stopped', [SESSION('conn / fix button', 'not_started', { why: 'another run holds the lock' }), SESSION('notes / week plan', 'needs_you', { why: 'it moved' })]) });
  const text = lab.plain(lab.box('switch-job'));
  assert.ok(text.includes('The switch stopped. 0 of 2 sessions switched to personal'), text);
  assert.ok(text.includes('conn / fix button not started Another run holds the lock.'), text);
  assert.ok(text.includes('notes / week plan needs you It moved. Nothing was typed into the pane.'), text);
});

test('a refused press says why and keeps nothing started; an older server says to restart it', async () => {
  const lab = await contextPage({ 'account-switch-run': { __error: { status: 409, code: 'stale_preview', message: 'That preview is old or was already used. Preview again.' } } });
  lab.tick(ALPHA);
  await lab.page.previewSwitch();
  await lab.page.startSwitch();
  assert.match(lab.section(), /That preview is old or was already used\. Preview again\./);
  assert.equal(lab.page.context.switchPreview, null);
  assert.equal(lab.page.context.picked.get(ALPHA), true, 'the ticks stay for another try');
  lab.routes['account-switch-preview'] = { __error: { status: 400, code: 'unknown_action', message: 'Unknown action.' } };
  lab.routes['account-switch-status'] = { __error: { status: 400, code: 'unknown_action', message: 'Unknown action.' } };
  await lab.page.previewSwitch();
  assert.match(lab.section(), /The organizer server is older than this page/);
  await lab.page.refreshAll();
  assert.doesNotMatch(lab.section(), /progress could not be read/);
});
