'use strict';

// "Refresh all" on the Context window, through the page's whole script in the stand-in browser (page-harness.js): what one press asks
// the server for, what the page says while the reads run, and what every row says afterwards. Every answer is made up: no quota-axi,
// no Codex, no sign-in file and no credential is involved.

const test = require('node:test');
const assert = require('node:assert/strict');
const { bootPage } = require('./page-harness');

const clock = (iso) => new Date(iso).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });
const GAUGE = { thresholds: { warn: 70, high: 85 }, rows: [{ id: 'a1b2c3d4', map: 'alpha agent', kind: 'claude', percent: 42, tokens: 84000, estimated: false, busy: 'idle', age_s: 20, herdr_session: 'lab', pane_id: 'p1', title: 'alpha', tab_label: 'alpha' }] };
const LEADER = { workspace: 'leader-space', rows: [], unexpected: [] };
const windows = (session) => ['five_hour', 'seven_day', 'model:fable'].map((id, index) => ({ id, label: id, percent_used: session + index, resets_at: new Date(Date.now() + 3 * 3600000).toISOString(), elapsed_percent: 40, pace: 'behind', projected_exhausted_at: null }));
const readable = (label, session) => ({ label, ok: true, windows: windows(session), read_at: new Date().toISOString() });
const EXPIRED = 'Its saved Claude sign-in has expired, and this page never renews one. Open Claude with this account once so it renews, then refresh.';
const OLD_READING = new Date(Date.now() - 3 * 86400000).toISOString();
const codexAnswer = () => ({ week: { since: '2026-12-14', credits: 10, usd: 0.4 }, month: { since: '2026-12-01', credits: 100, usd: 4 }, usd_per_credit: 0.04, month_limit: 5000, models: [], data_through: '2026-12-14', read_at: new Date().toISOString() });
const gate = () => { let open; const wait = new Promise((resolve) => { open = resolve; }); return { wait, open }; };

// The page on the Context tab, with the server's answers in `routes` (changeable between presses).
async function contextPage(routes) {
  const lab = await bootPage({ routes });
  lab.page.state.view = 'context';
  const section = () => lab.elements.get('#context-section').htmlText;
  // Every row's stamp, as [tone, words]: the Claude accounts first, then the Codex credits.
  const stamps = () => [...section().matchAll(/<span class="updated plan-stamp([^"]*)">([^<]*)<\/span>/g)].map((match) => [match[1].trim(), match[2]]);
  const asked = (action) => lab.calls.filter((call) => call.action === action);
  return { ...lab, section, stamps, asked };
}

const ordinary = () => ({
  'context-gauge': GAUGE,
  'leader-space': LEADER,
  'account-switch-accounts': { accounts: [{ name: 'personal', kind: 'personal' }], error: null },
  'plan-usage': { read_at: null, accounts: [readable('work', 15), { label: 'org2', ok: false, code: 'plan_expired', reason: EXPIRED }, { label: 'personal 2', ok: false, code: 'plan_expired', reason: EXPIRED, last_read_at: OLD_READING }] },
  'codex-credits': codexAnswer,
});

test('Refresh all: one press reads the sessions, the account map and the last run of the switch, every Claude account without the reuse window, and the Codex credits, once each', async () => {
  const lab = await contextPage(ordinary());
  const before = lab.calls.length;
  await lab.page.refreshAll();
  const made = lab.calls.slice(before).map((call) => call.action).sort();
  assert.deepEqual(made, ['account-switch-accounts', 'account-switch-status', 'codex-credits', 'context-gauge', 'leader-space', 'plan-usage'], 'one read of each, and nothing else');
  assert.deepEqual(lab.asked('plan-usage')[0].params, { fresh: true }, 'the Claude read asks the vendor again instead of reusing a reading');
  assert.match(lab.section(), /alpha agent/, 'the session table is drawn');
});

test('Refresh all: it is the only refresh control in the window, and no row has a button of its own', async () => {
  const lab = await contextPage(ordinary());
  await lab.page.refreshAll();
  const markup = lab.section();
  assert.equal((markup.match(/id="context-reload"/g) || []).length, 1);
  assert.match(markup, /id="context-reload"[^>]*>Refresh all<\/button>/);
  assert.equal(/plan-reload|codex-reload|Refresh plan|Refresh credits/.test(markup), false);
  const rows = markup.slice(markup.indexOf('id="plan-card"'), markup.indexOf('Sessions by context used'));
  assert.equal(/<button/.test(rows), false, 'the Claude and Codex rows hold no button');
});

test('Refresh all: while the reads run the control and every row say so, and afterwards every row has a read or a failed stamp', async () => {
  const routes = ordinary();
  const lab = await contextPage(routes);
  await lab.page.refreshAll();
  const slow = { plan: gate(), codex: gate(), gauge: gate() };
  routes['plan-usage'] = async () => { await slow.plan.wait; return ordinary()['plan-usage']; };
  routes['codex-credits'] = async () => { await slow.codex.wait; return codexAnswer(); };
  routes['context-gauge'] = async () => { await slow.gauge.wait; return GAUGE; };
  const done = lab.page.refreshAll();
  await new Promise((resolve) => setImmediate(resolve));
  let markup = lab.section();
  assert.match(markup, /class="primary-btn busy" disabled aria-busy="true"[^>]*>Refreshing…<\/button>/, 'the control is off and says it is working');
  assert.deepEqual(lab.stamps().map((item) => item[1]), ['reading…', 'reading…', 'reading…', 'reading…'], 'three Claude accounts and the Codex credits are all being read');
  assert.equal((markup.match(/class="plan-row is-reading"/g) || []).length, 4, 'each row is dimmed, not blanked: its numbers stay drawn');
  assert.match(markup, /Session <b>15%/, 'the old numbers stay on screen while the new read runs');
  assert.match(markup, /<span class="updated">sessions reading…<\/span>/, 'the heading says the session table is being read too');
  slow.plan.open(); slow.codex.open(); slow.gauge.open();
  await done;
  markup = lab.section();
  assert.match(markup, /id="context-reload"[^>]*>Refresh all<\/button>/);
  assert.equal(/id="context-reload"[^>]*disabled/.test(markup), false, 'the control is back');
  assert.match(markup, /<span class="updated">sessions read /, 'and the heading dates the session table again');
  const checked = lab.page.plan.checkedAt;
  assert.deepEqual(lab.stamps().map((item) => item[0]), ['', 'failed', 'failed', ''], 'a read row has no tone, a failed one is marked');
  const words = lab.stamps().map((item) => item[1]);
  assert.match(words[0], /^read /);
  assert.equal(words[1], `failed ${clock(checked)}`, 'a failed row says when it was tried');
  assert.equal(words[2].startsWith(`failed ${clock(checked)} · last good `), true, 'and when quota-axi last had a good reading, never as a current one');
  assert.match(words[3], /^read /);
});

test('Refresh all: one failing read blanks nothing else, and the failed row says it failed', async () => {
  const routes = ordinary();
  routes['codex-credits'] = () => { throw new Error('Codex credits need a fresh Codex sign-in (the saved one expired). Open codex once to renew it, then refresh.'); };
  const lab = await contextPage(routes);
  await lab.page.refreshAll();
  const markup = lab.section();
  assert.match(markup, /Session <b>15%/, 'the Claude row still reads');
  assert.match(markup, /alpha agent/, 'the session table still reads');
  assert.match(markup, /Codex credits unavailable/);
  assert.match(markup, /scope-note error plan-error">Codex credits need a fresh Codex sign-in/, 'the reason is kept, in words');
  assert.deepEqual(lab.stamps().map((item) => item[0]), ['', 'failed', 'failed', 'failed']);
  const checked = lab.page.codex.checkedAt;
  assert.equal(lab.stamps()[3][1], `failed ${clock(checked)}`);
});

test('Codex credits: the month reads as a share of the limit when one is set, and as plain credits when none is', async () => {
  const routes = ordinary();
  const lab = await contextPage(routes);
  await lab.page.refreshAll();
  assert.match(lab.section(), /Month to date <b>2%<\/b><span class="plan-reset">100 of 5[^<]?000 credits/, 'with a limit: a percent');
  routes['codex-credits'] = () => ({ ...codexAnswer(), month_limit: null });
  await lab.page.refreshAll();
  const markup = lab.section();
  assert.match(markup, /Month to date <b>100<\/b><span class="plan-reset">credits \(4\.00\$\)/, 'with none: the credits and the dollars');
  assert.match(markup, /set month_limit in ~\/\.config\/conn\/codex-credits\.json/, 'and the tooltip says where the limit goes');
  assert.equal(/NaN|null|undefined/.test(markup.slice(markup.indexOf('id="codex-card"'))), false);
});

test('Refresh all: a whole Claude read that fails is one failed row with the reason, and the Codex credits still read', async () => {
  const routes = ordinary();
  routes['plan-usage'] = () => { throw new Error('Claude plan usage could not be read. Is quota-axi installed and on PATH?'); };
  const lab = await contextPage(routes);
  await lab.page.refreshAll();
  const markup = lab.section();
  assert.match(markup, /Claude plan unavailable/);
  assert.match(markup, /scope-note error plan-error">Claude plan usage could not be read/);
  assert.deepEqual(lab.stamps().map((item) => item[0]), ['failed', ''], 'the Claude row failed, the Codex row read');
});

test('Refresh all: a row that recovers between two presses shows its numbers after one press', async () => {
  const routes = ordinary();
  const lab = await contextPage(routes);
  await lab.page.refreshAll();
  assert.equal(/Session <b>51%/.test(lab.section()), false);
  assert.match(lab.section(), /this page never renews one/);
  routes['plan-usage'] = { read_at: null, accounts: [readable('work', 16), { label: 'org2', ok: false, code: 'plan_expired', reason: EXPIRED }, readable('personal 2', 51)] };
  await lab.page.refreshAll();
  assert.match(lab.section(), /personal 2<\/span>[\s\S]*Session <b>51%/, 'the recovered account shows its numbers');
  assert.deepEqual(lab.stamps().map((item) => item[0]), ['', 'failed', '', ''], 'and a read stamp in place of the failure');
  assert.equal(lab.asked('plan-usage').length, 2, 'one read for each press');
});

test('Refresh all: a press while a read is already running starts no second read', async () => {
  const routes = ordinary();
  const lab = await contextPage(routes);
  const slow = gate();
  routes['plan-usage'] = async () => { await slow.wait; return ordinary()['plan-usage']; };
  const first = lab.page.refreshAll();
  await new Promise((resolve) => setImmediate(resolve));
  await lab.page.refreshAll();
  assert.equal(lab.asked('plan-usage').length, 1);
  assert.equal(lab.asked('codex-credits').length, 1);
  assert.equal(lab.page.contextBusy(), true);
  slow.open();
  await first;
  assert.equal(lab.page.contextBusy(), false);
});

test('Refresh all: before the first read the rows say so, and a Claude read with no account signed in is a read, not a failure', async () => {
  const routes = ordinary();
  routes['plan-usage'] = { read_at: null, accounts: [] };
  const lab = await contextPage(routes);
  lab.page.renderContext();
  assert.deepEqual(lab.stamps().map((item) => item[1]), ['not read yet', 'not read yet']);
  await lab.page.refreshAll();
  assert.match(lab.section(), /No Claude account is signed in/);
  assert.deepEqual(lab.stamps().map((item) => item[0]), ['', ''], 'an empty list answered fine');
});

test('Refresh all: when the reads end, focus goes back to the new button once, and a draw nobody asked for gives none', async () => {
  const lab = await contextPage(ordinary());
  let focused = 0;
  lab.page.renderContext();
  // The section is rebuilt on every draw, so the page asks for focus on the button it drew last.
  lab.elements.get('#context-reload').focus = () => { focused += 1; };
  lab.page.context.refocus = true;
  await lab.page.refreshAll();
  assert.equal(focused, 1);
  assert.equal(lab.page.context.refocus, false);
  lab.page.renderContext();
  assert.equal(focused, 1, 'a later draw does not take focus');
});
