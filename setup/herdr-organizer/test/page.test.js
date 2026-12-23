'use strict';

// Static checks on the page source. The page is a single HTML file, so these guard the
// properties that must not regress without driving a browser.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');

const html = fs.readFileSync(path.join(__dirname, '..', '..', '..', 'apps', 'wip-herdr-workspace-organizer.html'), 'utf8');

// What the server puts in the snapshot: python3 and the absolute path of the tool it runs (api.test.js proves the server side).
const ORGANIZER = 'python3 /lab/conn/setup/herdr/workspace-organizer.py';
// The page's own block that decides whether a command can be built (the pattern, the note, organizerCall, the stale-server check),
// for the tests that run slices of the page script on their own.
const toolBlock = () => html.slice(html.indexOf('const ORGANIZER_COMMAND_PATTERN'), html.indexOf('const escapeHtml'));

test('the page only fetches from the organizer API, never from a raw static file', () => {
  const targets = [...html.matchAll(/fetch\(\s*(['"`])([^'"`]*)\1/g)].map((match) => match[2]);
  assert.ok(targets.length >= 3, 'found the fetch calls');
  for (const target of targets) assert.match(target, /^\/api\//, target);
  assert.equal(/live-snapshot\.json['"`]/.test(html.replace(/<!--[\s\S]*?-->/, '')), false, 'the page does not name the raw snapshot file');
  assert.equal(html.includes('DATA_URL'), false, 'the static snapshot fallback is gone');
});

test('the snapshot error state shows the failure instead of falling back', () => {
  const load = html.slice(html.indexOf('const load = async'), html.indexOf('const refreshSnapshot'));
  assert.match(load, /api\.run\('snapshot-data'\)/);
  assert.match(load, /Snapshot unavailable/);
  assert.equal(/fetch\(/.test(load), false, 'load() has no second fetch to fall back on');
});

test('write actions send a confirm token and the page never builds a command for the server', () => {
  for (const action of ['verify-apply', 'save-manual-identity', 'seal-bundle']) {
    const call = html.slice(html.indexOf(`'${action}'`));
    assert.match(call.slice(0, 400), /confirm:/, action);
  }
  assert.equal(/\bcommand:\s*|\bargs:\s*|shell:\s*/.test(html.slice(html.indexOf('const api = {'), html.indexOf('const restart = {'))), false);
});

test('bundles that are not compatible are never offered for a preview', () => {
  assert.match(html, /bundle\.ready && bundle\.compatible/);
});

test('archive all: the page only previews through the server and copies the execute command', () => {
  const calls = [...html.matchAll(/api\.run\('([^']+)'/g)].map((match) => match[1]);
  assert.ok(calls.includes('archive-all-preview'));
  for (const name of calls) assert.equal(/archive-all$|restore|execute/.test(name), false, name);
  assert.equal(/api\.run\([^)]*archive-all[^)]*--execute/.test(html), false);
});

test('restore all is copy-only, built from a validated batch id, and disabled when nothing is archived', () => {
  const view = html.slice(html.indexOf('const batchView = (batch'), html.indexOf('const batchesView'));
  assert.match(view, /BATCH_ID_PATTERN\.test\(id\)/);
  assert.match(view, /canRestore = valid && counts\.archived > 0/);
  assert.match(view, /restore-batch --batch \$\{id\}/);
  assert.match(view, /--resume-agents --execute --confirm \$\{id\}/);
  assert.equal(/api\.run/.test(view), false, 'the group card never calls the server');
  assert.match(view, /Copy restore all \+ resume agents/);
  assert.match(view, /Copy restore all \(layout only\)/);
});

test('the session id field in a skipped row reuses the manual identity flow and saves with a confirm token', () => {
  assert.match(html, /manualFormView\(session, \{ pane_id: pane\.pane_id/);
  assert.match(html, /const rerenderManual = \(\) => \{ renderRestart\(\); renderArchiveAll\(\); \}/);
  const call = html.slice(html.indexOf("'save-manual-identity'"));
  assert.match(call.slice(0, 400), /confirm: `save:\$\{pane\}`/);
});

// Behavioural check: the page's own pane-view functions are cut out of the source and run with minimal stand-ins,
// so what a skipped pane shows depends on what the identity check said, not on the text of the source.
function loadPaneView(restart, archiveAll) {
  const vm = require('vm');
  const slice = (from, to) => html.slice(html.indexOf(from), html.indexOf(to));
  const code = [
    slice('const archivePaneState = ', 'const archiveCheckSeconds'),
    slice('const archiveCheckSeconds', 'const archiveAllPaneView'),
    slice('const archiveAllPaneView', 'const archiveAllSkippedView'),
  ].join('\n');
  const context = {
    restart,
    state: { archiveAll },
    escapeHtml: (value) => String(value ?? ''),
    manualKey: (session, pane) => `${session}|${pane}`,
    manualFormView: () => '<form data-manual-form>',
    plural: (count, one, many) => `${count} ${count === 1 ? one : (many || one + 's')}`,
    CLASS_LABELS: { candidate_ambiguous: ['Ambiguous', 'warn'], unresolved: ['Unresolved', 'bad'] },
    Date,
    Math,
  };
  vm.createContext(context);
  vm.runInContext(`${code}\nthis.view = archiveAllPaneView; this.paneState = archivePaneState;`, context);
  return context;
}

const baseAa = () => ({ checking: {}, checkStarted: {}, applying: false, applied: {} });
const baseRestart = (rows) => ({ manual: {}, applyResult: {}, verify: rows ? { demo: { data: { rows } } } : {} });
const pane = { pane_id: 'w6:p2', client: 'codex' };

test('skipped pane: before the identity check it offers both a check and setting the session id directly', () => {
  const { view } = loadPaneView(baseRestart(null), baseAa());
  const out = view('demo', pane);
  assert.match(out, /Check identity/);
  assert.match(out, /Set session id/);
  assert.equal(/<form/.test(out), false, 'the form opens only when asked');
  const restart = baseRestart(null);
  restart.manual['demo|w6:p2'] = { open: true, client: 'codex', draft: '' };
  assert.match(loadPaneView(restart, baseAa()).view('demo', pane), /<form data-manual-form>/);
});

test('skipped pane: a session id can be set while the identity check is still running', () => {
  const aa = baseAa();
  aa.checking.demo = true;
  aa.checkStarted.demo = Date.now();
  const restart = baseRestart(null);
  assert.match(loadPaneView(restart, aa).view('demo', pane), /checking identities[\s\S]*Set session id/);
  restart.manual['demo|w6:p2'] = { open: true, client: 'codex', draft: '' };
  assert.match(loadPaneView(restart, aa).view('demo', pane), /<form data-manual-form>/);
});

test('the save sends the replace confirmation only when the pane already has a different session', () => {
  assert.match(html, /replace_existing: entry\.replace === true/);
  assert.match(html, /failure\.code === 'pane_registered'\) current\.needsReplace = true/);
  assert.match(html, /data-action="manual-replace"/);
});

test('skipped pane: a pane the check verified offers apply and never the id form (it cannot work for it)', () => {
  const { view } = loadPaneView(baseRestart([{ pane_id: 'w6:p2', verified: true, classification: 'handle_verified', candidates: 1 }]), baseAa());
  const out = view('demo', pane);
  assert.match(out, /Apply verified identities/);
  assert.match(out, /not registered yet/);
  assert.equal(/Set session id|<form/.test(out), false);
});

test('skipped pane: an ambiguous or unresolved pane gets the id form, with its candidate count', () => {
  const restart = baseRestart([{ pane_id: 'w6:p2', verified: false, classification: 'candidate_ambiguous', candidates: 5 }]);
  restart.manual['demo|w6:p2'] = { open: true, client: 'codex', draft: '' };
  const out = loadPaneView(restart, baseAa()).view('demo', pane);
  assert.match(out, /Ambiguous/);
  assert.match(out, /5 candidate sessions/);
  assert.match(out, /Close form/);
  assert.match(out, /<form data-manual-form>/);
  restart.manual = {};
  assert.match(loadPaneView(restart, baseAa()).view('demo', pane), /Set session id/);
});

test('skipped pane: progress shows elapsed seconds while the check runs, and a registered pane says so', () => {
  const aa = baseAa();
  aa.checking.demo = true;
  aa.checkStarted.demo = Date.now() - 12000;
  assert.match(loadPaneView(baseRestart(null), aa).view('demo', pane), /checking identities… 1[12]s/);
  const restart = baseRestart([{ pane_id: 'w6:p2', verified: true, classification: 'handle_verified', candidates: 1 }]);
  const applied = baseAa();
  applied.applied.demo = { written: 3, skipped: 0 };
  const done = loadPaneView(restart, applied).view('demo', pane);
  assert.match(done, /applied, preview again/);
  assert.match(done, /the tool wrote 3 identities/);
  assert.match(done, /does not show this pane was one of them/);
  assert.equal(/registered<|Registered/.test(done), false, 'it never claims this pane is registered');
  assert.equal(/Apply verified identities/.test(done), false);
});

test('skipped pane: a pane the check did not list asks for a fresh check instead of a dead end', () => {
  const out = loadPaneView(baseRestart([{ pane_id: 'w9:p9', verified: false, classification: 'unresolved', candidates: 0 }]), baseAa()).view('demo', pane);
  assert.match(out, /Check again/);
  assert.equal(/<form/.test(out), false);
});

test('group card: each archived member has its own copy-only restore, and delete is offered for every group', () => {
  const view = html.slice(html.indexOf('const ARCHIVE_ID_PATTERN'), html.indexOf('const batchesView'));
  assert.match(view, /member\.status === 'archived' \? memberRestoreCommand/);
  assert.match(view, /restore --archive \$\{member\.archive_id\} --resume-agents --execute --confirm \$\{member\.archive_id\}/);
  assert.match(view, /ARCHIVE_ID_PATTERN\.test\(member\.archive_id/);
  assert.match(view, /delete-batch --batch \$\{id\} --archives --execute --confirm delete-archives:\$\{id\}/);
  assert.match(view, /delete-batch --batch \$\{id\} --execute --confirm \$\{id\}/);
  assert.match(view, /valid && removable/);
  assert.match(view, /Copy delete group record only/);
  assert.equal(/api\.run/.test(view), false, 'the group card never calls the server');
  assert.equal(/--force/.test(view), false);
});

test('skipped pane: an apply result from the Restart tab or an earlier check never marks this pane as done', () => {
  const restart = baseRestart([{ pane_id: 'w6:p2', verified: true, classification: 'handle_verified', candidates: 1 }]);
  restart.applyResult.demo = { written: 14, skipped: 0 };
  const out = loadPaneView(restart, baseAa()).view('demo', pane);
  assert.match(out, /Apply verified identities/);
  assert.equal(/applied, preview again/.test(out), false);
  const failed = baseAa();
  failed.applied.demo = { error: 'The apply step returned nothing.' };
  const retry = loadPaneView(restart, failed).view('demo', pane);
  assert.match(retry, /The apply step returned nothing\./);
  assert.match(retry, /Apply verified identities/, 'a failed apply can be retried');
});

test('skipped pane: no state renders a literal template placeholder', () => {
  const states = [
    [baseRestart(null), baseAa()],
    [baseRestart([{ pane_id: 'w6:p2', verified: true, classification: 'handle_verified', candidates: 1 }]), baseAa()],
    [baseRestart([{ pane_id: 'w6:p2', verified: false, classification: 'candidate_ambiguous', candidates: 5 }]), baseAa()],
    [baseRestart([{ pane_id: 'w9:p9', verified: false, classification: 'unresolved', candidates: 0 }]), baseAa()],
  ];
  const applied = baseAa();
  applied.applied.demo = { written: 1 };
  states.push([baseRestart([{ pane_id: 'w6:p2', verified: true, classification: 'handle_verified', candidates: 1 }]), applied]);
  const checking = baseAa();
  checking.checking.demo = true;
  states.push([baseRestart(null), checking]);
  for (const [restart, aa] of states) {
    const out = loadPaneView(restart, aa).view('demo', pane);
    assert.equal(out.includes('${'), false, out);
  }
});

test('group card: permanent delete needs its own confirm value and shows a visible warning, not only a tooltip', () => {
  const view = html.slice(html.indexOf('const ARCHIVE_ID_PATTERN'), html.indexOf('const batchesView'));
  assert.match(view, /--archives --execute --confirm delete-archives:\$\{id\}/);
  assert.equal(/--archives --execute --confirm \$\{id\}/.test(view), false, 'the record-only confirm value cannot be reused');
  assert.match(view, /<div class="archive-meta"[^`]*Delete group \+ \$\{plural\(removable, 'archive'\)\} is permanent\./);
  assert.match(view, /still archived, so/);
});

test('group card: a layout-only copy keeps every restore command, shows layout open, and never counts as restored', () => {
  const view = html.slice(html.indexOf('const hasOpenLayout'), html.indexOf('const batchesView'));
  // the open copy counts only while Herdr still lists the workspace, and only for an archived member
  assert.match(view, /member\.status === 'archived' && Boolean\(member\.layout_workspace_id\) && liveIds\.has\(member\.layout_workspace_id\)/);
  assert.match(view, /\[layoutOpen, 'layout open'\]/);
  // the per-member and group resume commands stay for an archived member, whatever its layout copy
  assert.match(view, /const restoreCommand = member\.status === 'archived' \? memberRestoreCommand\(member, session\) : ''/);
  // layout only is offered only while some archived member has no open copy, so it cannot make duplicates
  assert.match(view, /const canLayout = canRestore && layoutOpen < archivedMembers\.length/);
  assert.equal(/--force/.test(view), false);
  const batches = html.slice(html.indexOf('const batchesView'), html.indexOf('// ---- Snapshot-backed views'));
  assert.match(batches, /new Set\(\(data\.workspaces \|\| \[\]\)\.map\(workspace => workspace\.id\)\)/);
});

test('cleanup card: a workspace of only empty tabs is shown as closing entirely, with the guarded cases explained', () => {
  const view = html.slice(html.indexOf('const cleanupAllView'), html.indexOf('const runCleanupPreview'));
  assert.match(view, /workspace\.close_workspace \? 'closes entirely'/);
  assert.match(view, /the whole workspace closes with its last tab/);
  assert.match(view, /the command would run inside this workspace/);
  assert.match(view, /it is the only workspace in the session/);
  assert.match(view, /totals\.workspaces_to_close/);
  assert.equal(/api\.run\([^)]*execute/.test(view), false, 'the page still only copies the closing command');
  assert.equal(/keeps one/.test(view), false, 'the old promise that one tab always stays is gone');
});

test('add tabs to the archive group: copy-only, validated ids, finished same-session groups only, no override', () => {
  const panel = html.slice(html.indexOf('const TAB_ID_PATTERN'), html.indexOf('const archiveTabKey'));
  assert.match(panel, /selected\.every\(tab => TAB_ID_PATTERN\.test\(tab\.id\)\)/);
  assert.match(panel, /BATCH_ID_PATTERN\.test\(batch\.batch_id/);
  assert.match(panel, /\['completed', 'completed_with_failures'\]\.includes\(batch\.status\)/);
  assert.match(panel, /batch\.herdr_session === data\.herdr_session/);
  assert.match(panel, /\$\{batchTool\} add-tabs-to-batch --batch \$\{destination\} \$\{tabArgs\}/);
  assert.match(panel, /organizerCall\(` --session \$\{batchSession\}`, data\)/, 'the add command names the group\'s session after the tool');
  assert.match(panel, /--execute --confirm \$\{destination\}/);
  assert.equal(/--force|--allow-active|--allow-unresumable-agents/.test(panel), false);
  assert.equal(html.includes("api.run('add-tabs"), false, 'the page never runs the command itself');
});

test('add tabs to the archive group: three modes, a disabled state with a reason, and no literal placeholder', () => {
  const panel = html.slice(html.indexOf('const TAB_MODES'), html.indexOf('const archiveTabKey'));
  assert.match(panel, /\['batch', 'Add to archive group'\]/);
  assert.match(panel, /Run Archive all again to finish it/);
  assert.match(panel, /This session has no archive group yet\. The command starts it with these tabs/);
  assert.match(panel, /id="copy-move-tabs" \$\{command \? '' : 'disabled'\}/);
  assert.match(html, /data-tabs-mode/);
  assert.equal(html.includes('toggle-selected-tabs-action'), false, 'the two-way toggle is gone');
});

test('the selected-tabs panel has a dismiss button that clears the selection, and Esc does the same', () => {
  assert.equal((html.match(/data-panel-close="tabs"/g) || []).length, 1);
  assert.ok((html.match(/data-panel-close="archived"/g) || []).length >= 2, 'the restore panel and its one-archive notice both have it');
  assert.match(html, /\(state\.view === 'archives' \? state\.selectedArchivedTabs : state\.view === 'group' \? state\.selectedGroupTabs : state\.selectedTabs\)\.clear\(\)/);
  assert.match(html, /event\.key !== 'Escape'/);
  assert.match(html, /addEventListener\('click', dismissSelection\)/);
});

// Runs the page's own Move panel on plain data.
function movePanel(selectedLabels, { chosen = '' } = {}) {
  const line = name => html.split('\n').find(row => row.trim().startsWith('const ' + name + ' = ')).trim();
  const escapeHtml = value => String(value).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
  const source = html.slice(html.indexOf('const TAB_MODES'), html.indexOf('const archiveTabKey'));
  const workspaces = [
    { id: 'wBK', label: 'leader-space', tab_count: 2, tabs: [{ id: 'wBK:t1', label: 'leader-demo' }, { id: 'wBK:t2', label: 'big-boss' }] },
    { id: 'wA8', label: 'demo', tab_count: 3, tabs: [{ id: 'wA8:t1', label: 'shell' }, { id: 'wA8:t2', label: 'claude' }, { id: 'wA8:t3', label: 'leader-ops' }] },
    { id: 'wB1', label: 'ops', tab_count: 0, tabs: [] },
  ];
  const ids = { 'leader-demo': 'wBK:t1', 'big-boss': 'wBK:t2', shell: 'wA8:t1', claude: 'wA8:t2', 'leader-ops': 'wA8:t3' };
  const state = { selectedTabs: new Set(selectedLabels.map(label => ids[label])), selectedTabsAction: 'move', destinationWorkspace: chosen, selectedTabsArchive: '', selectedTabsBatch: '' };
  const { movePanelView } = new Function('escapeHtml', 'state', [toolBlock(), line('TAB_ID_PATTERN'), line('SESSION_NAME_PATTERN'), 'const BATCH_ID_PATTERN = /^batch-[0-9]{8}-[0-9]{6}(-[0-9]+)?$/;', source, 'return { movePanelView };'].join('\n'))(escapeHtml, state);
  const out = movePanelView({ organizer_command: ORGANIZER, workspaces, archives: [], batches: [], herdr_session: 'demo' });
  const options = [...out.matchAll(/<option value="([^"]*)"/g)].map(match => match[1]);
  return { out, options, state, command: (out.match(/id="copy-move-tabs"[^>]*data-command="([^"]*)"/) || [])[1] };
}

test('the Move panel follows the leader rule and starts with nothing chosen', () => {
  // leader-space is the first workspace on the operator's machine, which used to make it the default for any tab.
  const ordinary = movePanel(['shell']);
  assert.deepEqual(ordinary.options, ['', 'wB1'], 'an ordinary tab is offered no leader-space, and not its own workspace');
  assert.equal(ordinary.command, '', 'no destination is chosen, so there is no command to copy');
  assert.equal(ordinary.state.destinationWorkspace, '', 'a computed default is never stored');
  const leader = movePanel(['leader-ops']);
  assert.deepEqual(leader.options, ['', 'wBK'], 'a leader tab is offered only leader-space');
  assert.equal(leader.command, '', 'and still has to be picked');
  assert.deepEqual(movePanel(['big-boss']).options, [''], 'a leader tab already in leader-space has no other place to go');
  const mixed = movePanel(['leader-demo', 'shell']);
  assert.deepEqual(mixed.options, [''], 'a mix has no destination');
  assert.match(mixed.out, /Leader tabs and other tabs cannot go into one workspace/);
  // A pick the user made counts while it is offered, and not otherwise.
  const picked = movePanel(['shell'], { chosen: 'wB1' });
  assert.equal(picked.command, `${ORGANIZER} move-tabs --tab wA8:t1 --to-workspace wB1 --execute --confirm wB1`);
  assert.equal(movePanel(['shell'], { chosen: 'wBK' }).command, '', 'a stale choice of leader-space is not used');
  assert.equal(/<option value="[^"]+" selected/.test(ordinary.out), false, 'no workspace is marked selected');
});

test('the Archive mode starts with no archive chosen, so a selection never lands in an unrelated archive (R7-7)', () => {
  const line = name => html.split('\n').find(row => row.trim().startsWith('const ' + name + ' = ')).trim();
  const escapeHtml = value => String(value).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
  const source = html.slice(html.indexOf('const TAB_MODES'), html.indexOf('const archiveTabKey'));
  const run = chosen => {
    const state = { selectedTabs: new Set(['wA8:t1']), selectedTabsAction: 'archive', destinationWorkspace: '', selectedTabsArchive: chosen, selectedTabsBatch: '' };
    const { movePanelView } = new Function('escapeHtml', 'state', [toolBlock(), line('TAB_ID_PATTERN'), line('SESSION_NAME_PATTERN'), 'const BATCH_ID_PATTERN = /^batch-[0-9]{8}-[0-9]{6}(-[0-9]+)?$/;', source, 'return { movePanelView };'].join('\n'))(escapeHtml, state);
    const out = movePanelView({ organizer_command: ORGANIZER, workspaces: [{ id: 'wA8', label: 'demo', tab_count: 1, tabs: [{ id: 'wA8:t1', label: 'shell' }] }], archives: [{ archive_id: '20261019-demo-a', status: 'archived', workspace_label: 'unrelated' }, { archive_id: '20261020-demo-b', status: 'archived', workspace_label: 'other' }], batches: [], herdr_session: 'demo' });
    return { out, state, command: (out.match(/id="copy-move-tabs"[^>]*data-command="([^"]*)"/) || [])[1] };
  };
  const none = run('');
  assert.equal(none.command, '', 'no archive picked: no command');
  assert.equal(none.state.selectedTabsArchive, '', 'a computed default is never stored');
  assert.equal(/<option value="[^"]+" selected/.test(none.out), false);
  assert.match(none.out, /<option value="">Choose destination<\/option>/);
  assert.equal(run('20261020-demo-b').command, `${ORGANIZER} archive-tabs --tab wA8:t1 --into-archive 20261020-demo-b --execute --confirm 20261020-demo-b`, 'a pick the user made is used');
  assert.equal(run('gone-archive').command, '', 'a stale pick is not used');
});

test('a leader selection in a move is offered only leader-space', () => {
  const { restoreDestinations } = require('node:vm').runInNewContext(`${html.slice(html.indexOf('const LEADER_WORKSPACE_LABEL = '), html.indexOf('const archiveTabKey = '))}; ({ restoreDestinations })`, {});
  const workspaces = [{ id: 'wBK', label: 'leader-space' }, { id: 'wA8', label: 'demo' }];
  assert.deepEqual(restoreDestinations(workspaces, [{ label: 'big-boss' }]).map(item => item.id), ['wBK']);
  assert.match(html, /restoreDestinations\(data\.workspaces\.filter\(workspace => !sourceWorkspaces\.has\(workspace\.id\)\), selected\)/, 'the Move panel uses the same rule as the restore panels');
});

// Runs the page's own rollover card on plain data.
function rolloverHarness(overrides = {}) {
  const escapeHtml = value => String(value).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
  const plural = (count, one) => `${count} ${count === 1 ? one : one + 's'}`;
  const source = html.slice(html.indexOf('// ---- Context rollover'), html.indexOf('// ---- Context view')).replace(/^    const rollover = \{.*$/m, '');
  const rollover = { loading: false, data: null, error: '', at: '', open: new Set(), pick: new Map(), confirm: null, busy: false, stopping: false, result: null, primary: new Map(), phrase: new Map(), ...overrides };
  const api = { run: async () => { throw new Error('no network in this test'); } };
  const functions = new Function('escapeHtml', 'plural', 'rollover', 'contextAge', 'api', 'planClock', 'state', 'renderContext', `${source}; return { rolloverCard, rolloverToken, rolloverArmBlock, rolloverPicked, rolloverVerdictText, rolloverBanner, rolloverPrimaryPanel, PRIMARY_PHRASE };`)(escapeHtml, plural, rollover, seconds => `${seconds} s ago`, api, () => '09:05', { view: 'context' }, () => {});
  return { ...functions, rollover };
}

const ROLLOVER_FILES = ['rollover-live', 'rollover-crew-live', 'rollover-off', 'rollover-primary-live', 'rollover-primary-off'];
function rolloverHome(extra = {}) {
  return { id: 'ha02f1cb9', label: 'fm-homes/main', status: 'ok', config: 'ok', watcher: 'running', is_secondmate_home: false, roller_log_age_seconds: 90,
    files: ROLLOVER_FILES.map(name => ({ name, state: 'absent', capability: 'read' })),
    effective: { second_mates: 'second mates: dry-run: config/rollover-live is absent, so nothing is sent or restarted', crew: 'crewmates and scouts: dry-run: config/rollover-crew-live is absent, so nothing is sent or restarted', primary: 'the primary: dry-run, nothing is sent or typed' },
    ids: { second_mates: { list: [{ id: 'sm-ok', ok: true }, { id: '<b>x</b>', ok: false, reason: 'harness' }] }, crew: { list: [{ id: 'crew-a', ok: true }, { id: 'crew-b', ok: true }] } },
    ...extra };
}

test('rollover card: one block per home, the reasons Arm is not offered, and what each file is', () => {
  const made = { name: 'rollover-live', state: 'regular', capability: 'read', ids_count: 2, origin: 'page' };
  const idle = { id: 'h11111111', label: 'firstmate-0b1c2d/2', status: 'ok', config: 'ok', watcher: 'stale_pid', is_secondmate_home: true, files: ROLLOVER_FILES.map(name => ({ name, state: 'absent' })), effective: null, ids: { second_mates: { list: [] }, crew: { list: [] } } };
  const withFile = rolloverHome({ files: ROLLOVER_FILES.map(name => (name === 'rollover-live' ? made : name === 'rollover-off' ? { name, state: 'regular', capability: 'read', origin: 'page_header_only' } : { name, state: 'absent', capability: 'read' })) });
  const { rolloverCard } = rolloverHarness({ data: { homes: [withFile, idle, { id: 'h2', label: 'gone', status: 'missing' }, { id: 'h3', label: 'nocfg', status: 'ok', config: 'missing', watcher: 'no_lock' }], unregistered_homes: 8, platform_supported: true }, at: '09:05' });
  const out = rolloverCard();
  assert.match(out, /watcher running/);
  assert.match(out, /watcher stopped/);
  assert.match(out, /no watcher right now/, 'a home with no lock is not called broken: a Claude-run firstmate starts its watcher between turns (R7-4)');
  assert.match(out, /made by this page/);
  assert.match(out, /has this page&#39;s header, no record: remove it by hand/);
  assert.match(out, /No watcher is running in this home right now, so nothing reads these files at this moment\. A firstmate run by Claude starts one at the end of each turn/);
  assert.match(out, /This home folder is not there/);
  assert.match(out, /does not create one/);
  assert.match(out, /8 other firstmate homes on this computer are not listed here, and Stop does not cover them/);
  assert.match(out, /&lt;b&gt;x&lt;\/b&gt; - not a Claude session/, 'ids are escaped and carry their reason');
  assert.match(out, /Second mates: 1 of 2 can be armed/);
  assert.equal(out.includes('could roll now'), false, 'the count is of ids that can be armed; the roller\'s own answer is the preview (R7-9)');
  assert.match(out, /<li class="none">crewmates and scouts: not read by this home's firstmate<\/li>|crewmates and scouts: dry-run/, 'every sentence names its kind');
  assert.match(out, /data-label="State"/, 'the cells carry labels for the stacked phone layout');
  assert.match(html, /\.ro-files \{ table-layout: fixed; \}/, 'the same column widths in every home');
  assert.match(html, /@media \(max-width: 600px\) \{\s*\.ro-files, \.ro-files tbody, \.ro-files tr, \.ro-files td \{ display: block;/, 'each file stacks below 600 px');
  assert.match(out, /read 09:05/);
  assert.match(out, /Stop every listed home/);
  assert.equal(/data-command/.test(out), false, 'nothing here copies a command');
  // Arm: disabled with a reason until an id is ticked, and for each condition the server also refuses
  const arm = kind => out.match(new RegExp(`data-ro-arm="${kind}"[^>]*>`))[0];
  assert.match(arm('second-mates'), /disabled/, 'the off file is present in the first home');
  assert.match(out, /The off file is present, so a live file would do nothing/);
  assert.equal((out.match(/data-ro-undo="rollover-live"/g) || []).length, 1, 'Remove only for a file the page made and recorded');
  assert.equal(/data-ro-undo="rollover-off"/.test(out), false, 'the off file with the header and no record has no button');
});

test('rollover card: Arm needs a ticked id and says why it is not offered', () => {
  const home = rolloverHome();
  const { rolloverCard, rolloverArmBlock, rolloverPicked, rolloverToken, rollover } = rolloverHarness({ data: { homes: [home], unregistered_homes: 0, platform_supported: true } });
  assert.equal(rolloverArmBlock(home, 'crew'), 'Tick at least one id.');
  assert.match(rolloverCard(), /data-ro-arm="crew"[^>]*disabled/);
  rollover.pick.set('ha02f1cb9|crew', new Set(['crew-b', 'crew-a', 'gone-id']));
  assert.deepEqual(rolloverPicked(home, 'crew'), ['crew-a', 'crew-b'], 'a tick for an id that no longer qualifies is dropped, and the list is sorted');
  assert.equal(rolloverArmBlock(home, 'crew'), '');
  const armed = rolloverCard();
  assert.equal(/data-ro-arm="crew"[^>]*disabled/.test(armed), false);
  assert.match(armed, /Arm crewmates and scouts \(2\)/);
  assert.equal(rolloverToken('ha02f1cb9', 'crew', ['crew-b', 'crew-a']), 'rollover-arm:ha02f1cb9:crew:crew-a,crew-b', 'the token the server expects');
  // each condition that blocks Arm
  const block = (changes, kind = 'crew') => rolloverArmBlock({ ...home, ...changes }, kind);
  assert.match(block({ watcher: 'beat_old' }), /No watcher runs in this home right now\. A firstmate run by Claude starts one at the end of each turn/);
  assert.match(block({ config: 'missing' }), /cannot be written to/);
  assert.match(block({ files: home.files.map(file => (file.name === 'rollover-crew-live' ? { ...file, capability: 'not_read' } : file)) }), /does not read this file/);
  assert.match(block({ files: home.files.map(file => (file.name === 'rollover-off' ? { ...file, state: 'symlink' } : file)) }), /off file is present[^]*Resume first/, 'the hint uses the verb on the button');
  assert.match(block({ files: home.files.map(file => (file.name === 'rollover-crew-live' ? { ...file, state: 'regular' } : file)) }), /already exists/);
  // the confirmation names the home, the file and the ids, and says a restart cannot be undone
  rollover.confirm = { kind: 'arm', home: 'ha02f1cb9', which: 'crew', ids: ['crew-a', 'crew-b'] };
  const confirm = rolloverCard();
  assert.match(confirm, /Arm crewmates and scouts in fm-homes\/main\?/);
  assert.match(confirm, /creates rollover-crew-live[^]*crew-a, crew-b/);
  assert.match(confirm, /A restart cannot be undone/);
  assert.match(confirm, /firstmate may ask each of those sessions for a handoff and restart each one/, 'the plural is worded for two ids');
  rollover.confirm = { kind: 'arm', home: 'ha02f1cb9', which: 'crew', ids: ['crew-a'] };
  assert.match(rolloverCard(), /firstmate may ask that session for a handoff and restart it\./, 'and for one');
  rollover.confirm = { kind: 'arm', home: 'ha02f1cb9', which: 'crew', ids: ['crew-a', 'crew-b'] };
  assert.match(confirm, /data-ro-go="arm"/);
  assert.match(confirm, /data-ro-cancel/);
  rollover.confirm = { kind: 'undo', home: 'ha02f1cb9', file: 'rollover-off' };
  assert.match(rolloverCard(), /Turn rolling back on in fm-homes\/main\?[^]*Every live switch still present/);
  rollover.confirm = null;
  rollover.result = { tone: 'bad', text: '2 of those ids cannot roll now. Nothing was written.', rows: ['<i>x</i>: no worktree'] };
  const refused = rolloverCard();
  assert.match(refused, /class="scope-note error" id="rollover-result"/);
  assert.match(refused, /&lt;i&gt;x&lt;\/i&gt;: no worktree/, 'a reason row is escaped');
  rollover.busy = true;
  assert.equal(/id="rollover-stop"[^>]*disabled/.test(rolloverCard()), false, 'Stop is never greyed out, even while another change runs (R7-2)');
  assert.match(rolloverCard(), /data-ro-arm="crew"[^>]*disabled/);
  assert.match(rolloverHarness({}).rolloverCard(), /class="skeleton"/);
  const failed = rolloverHarness({ error: 'Not found.' }).rolloverCard();
  assert.match(failed, /Not found\./);
  assert.match(failed, /id="rollover-stop"/, 'Stop stays on the card when the state read fails (R7-2)');
  assert.match(rolloverHarness({}).rolloverCard(), /id="rollover-stop"/, 'and while the first read is still running');
  assert.match(rolloverHarness({ data: { homes: [], unregistered_homes: 0, platform_supported: false } }).rolloverCard(), /needs macOS/);
  assert.match(rolloverHarness({ data: { homes: [home], unregistered_homes: 0, platform_supported: true }, open: new Set(['ha02f1cb9:Crewmates and scouts']) }).rolloverCard(), /data-ro-open="ha02f1cb9:Crewmates and scouts" open/, 'an opened list stays open across a redraw');
});

test('rollover card: the preview names who would roll for the ticked ids, in plain words, escaped, and only for those ids', () => {
  const home = rolloverHome();
  const results = [
    { id: 'crew-a', verdict: 'eligible', covered: false, detail: 'context 41% (90000 of 200000 tokens), idle' },
    { id: 'crew-b', verdict: 'ineligible', detail: 'context 12% of its 200000 window is below the 30% threshold' },
    { id: '<b>x</b>', verdict: 'skip', detail: 'only Claude sessions roll for now' },
  ];
  const { rolloverCard, rollover, rolloverVerdictText } = rolloverHarness({ data: { homes: [home], unregistered_homes: 0, platform_supported: true } });
  rollover.pick.set('ha02f1cb9|crew', new Set(['crew-a', 'crew-b']));
  assert.match(rolloverCard(), /data-ro-preview="crew"[^>]*>Check who would roll/);
  assert.equal(/data-ro-preview="crew"[^>]*disabled/.test(rolloverCard()), false);
  assert.match(rolloverCard(), /data-ro-preview="second-mates"[^>]*disabled/, 'nothing ticked for second mates');
  rollover.preview = { home: 'ha02f1cb9', kind: 'crew', ids: ['crew-a', 'crew-b'], loading: true, error: '', data: null, at: '' };
  assert.match(rolloverCard(), /Asking this home's firstmate/);
  assert.match(rolloverCard(), /data-ro-preview="crew"[^>]*disabled/, 'one question at a time');
  rollover.preview = { home: 'ha02f1cb9', kind: 'crew', ids: ['crew-a', 'crew-b'], loading: false, error: '', data: { results, eligible: 1 }, at: '09:07' };
  const out = rolloverCard();
  assert.match(out, /Asked this home's firstmate at 09:07\. 1 of 3 would roll\. This is a read-only check; nothing was changed\./);
  assert.match(out, /pill good">would roll once armed<\/span> crew-a/);
  assert.match(out, /pill warn">would not roll now<\/span> crew-b/);
  assert.match(out, /&lt;b&gt;x&lt;\/b&gt;/, 'an id is escaped');
  assert.match(out, /below the 30% threshold/);
  assert.deepEqual(rolloverVerdictText({ verdict: 'eligible', covered: true }), ['would roll at the next pass', 'good']);
  // ticking another id makes the earlier answer stale, so it is not shown for the new selection
  rollover.pick.set('ha02f1cb9|crew', new Set(['crew-a']));
  assert.equal(rolloverCard().includes('would roll once armed'), false);
  rollover.pick.set('ha02f1cb9|crew', new Set(['crew-a', 'crew-b']));
  rollover.preview = { ...rollover.preview, error: 'No watcher runs in that home.', data: null };
  assert.match(rolloverCard(), /ro-preview scope-note error">No watcher runs in that home\./);
  // the confirmation says whether the ids were checked
  rollover.preview = { home: 'ha02f1cb9', kind: 'crew', ids: ['crew-a', 'crew-b'], loading: false, error: '', data: { results, eligible: 1 }, at: '09:07' };
  rollover.confirm = { kind: 'arm', home: 'ha02f1cb9', which: 'crew', ids: ['crew-a', 'crew-b'] };
  assert.match(rolloverCard(), /Checked at 09:07: 1 of 3 would roll\./);
  rollover.preview = null;
  assert.match(rolloverCard(), /The ids were not checked against the roller's rules\./);
});

test('primary panel: apart from the other rows, hidden for a second-mate home, copy-only wiring check, and a typed phrase before the button works', () => {
  const home = rolloverHome({ primary_registered: true });
  const { rolloverCard, rolloverPrimaryPanel, PRIMARY_PHRASE, rollover } = rolloverHarness({ data: { homes: [home], unregistered_homes: 0, platform_supported: true } });
  const idle = rolloverCard();
  assert.match(idle, /<strong>Your own session<\/strong>/);
  assert.match(idle, /pill good">registered/);
  assert.match(idle, /data-ro-pcheck[^>]*>Check before arming/);
  assert.match(idle, /data-ro-pstop[^>]*>Stop the primary/);
  assert.equal(/data-ro-pstop[^>]*disabled/.test(idle), false, 'the primary Stop is never greyed out');
  assert.match(idle, /data-ro-copy="bin\/fm-primary-control\.sh wiring"/);
  assert.match(idle, /data-ro-copy="bin\/fm-rollover\.sh check --primary"/);
  assert.match(idle, /reads no settings file/, 'the page says it does not read the settings');
  assert.equal(/data-ro-parm/.test(idle), false, 'no arm button before a check passed');
  assert.equal(rolloverPrimaryPanel({ ...home, is_secondmate_home: true }), '', 'a second-mate home has no primary panel');
  // a failing check names each failing item and offers no arm step
  rollover.primary.set(home.id, { loading: false, error: '', at: '09:10', data: { ok: false, challenge: null, checklist: [{ key: 'config_ok', ok: true }, { key: 'primary_registered', ok: false, reason: 'The primary has not registered itself.' }] } });
  const failed = rolloverCard();
  assert.match(failed, /<span class="ro-tick">✗<\/span> the primary has registered itself<div class="ro-why">The primary has not registered itself\./);
  assert.match(failed, /Arming is not offered until every item passes/);
  assert.equal(/data-ro-parm/.test(failed), false);
  // a passing check shows the warning and the phrase box; the button follows the exact phrase
  rollover.primary.set(home.id, { loading: false, error: '', at: '09:10', data: { ok: true, challenge: 'a'.repeat(32), checklist: [{ key: 'config_ok', ok: true }, { key: 'watcher_running', ok: true }] } });
  const passed = rolloverCard();
  assert.match(passed, /This lets firstmate restart your own working session when it is eligible\. It will ask your session to save its work, then type \/clear into your pane\. It stays on until you remove it\. A restart cannot be undone\./);
  assert.match(passed, /Type <code>arm primary fm-homes\/main<\/code> to confirm/);
  assert.match(passed, /data-ro-parm[^>]*disabled>Arm primary rollover/, 'disabled until the phrase is typed');
  assert.match(passed, /good for 2 minutes and for one use/);
  rollover.phrase.set(home.id, 'arm primary fm-homes/main ');
  assert.match(rolloverCard(), /data-ro-parm[^>]*disabled>/, 'a trailing space is not the phrase');
  rollover.phrase.set(home.id, PRIMARY_PHRASE(home));
  assert.equal(/data-ro-parm[^>]*disabled/.test(rolloverCard()), false, 'the exact phrase turns the button on');
  rollover.busy = true;
  assert.match(rolloverCard(), /data-ro-parm[^>]*disabled>/, 'one change at a time');
  rollover.busy = false;
  assert.match(rolloverCard(), /value="arm primary fm-homes\/main"/, 'the typed text survives a redraw');
});

test('primary banner: shown while any primary live file exists, page-made or not, with Undo only for the page\'s own', () => {
  const live = origin => rolloverHome({ files: ROLLOVER_FILES.map(name => (name === 'rollover-primary-live' ? { name, state: 'regular', capability: 'read', origin } : { name, state: 'absent', capability: 'read' })) });
  const none = rolloverHarness({ data: { homes: [rolloverHome()], unregistered_homes: 0, platform_supported: true } });
  assert.equal(none.rolloverBanner(), '', 'no banner without a live primary file');
  assert.equal(rolloverHarness({}).rolloverBanner(), '', 'and none before the first read');
  const link = rolloverHarness({ data: { homes: [rolloverHome({ files: ROLLOVER_FILES.map(name => ({ name, state: name === 'rollover-primary-live' ? 'symlink' : 'absent', capability: 'read' })) })], unregistered_homes: 0, platform_supported: true } });
  assert.equal(link.rolloverBanner(), '', 'firstmate treats a link as absent, so no banner');
  const byPage = rolloverHarness({ data: { homes: [live('page')], unregistered_homes: 0, platform_supported: true } }).rolloverBanner();
  assert.match(byPage, /Primary rollover is live in <strong>fm-homes\/main<\/strong>: your own session can be restarted\./);
  assert.match(byPage, /data-ro-pstop[^>]*>Stop<\/button>/);
  assert.match(byPage, /data-ro-undo="rollover-primary-live"[^>]*>Undo<\/button>/);
  const byHand = rolloverHarness({ data: { homes: [live('other')], unregistered_homes: 0, platform_supported: true } }).rolloverBanner();
  assert.match(byHand, /Primary rollover is live/);
  assert.equal(/data-ro-undo/.test(byHand), false, 'a file made by hand is not removable from the page');
  assert.match(html, /section\.innerHTML = `\$\{rolloverBanner\(\)\}\$\{head\}/, 'the banner is at the top of the Context tab');
});

test('primary switch in the page: the token and phrase are built from the server\'s challenge, and the files table lets the page-made primary files go', () => {
  assert.match(html, /confirm: `rollover-primary-arm:\$\{home\.id\}:\$\{challenge\}`/);
  assert.match(html, /\(rollover\.phrase\.get\(home\.id\) \|\| ''\) !== PRIMARY_PHRASE\(home\)\) return;/, 'the click is ignored unless the phrase is exact');
  assert.match(html, /rollover\.primary\.delete\(home\.id\);\s*rollover\.phrase\.delete\(home\.id\);/, 'a challenge is dropped from the page when it is used');
  assert.match(html, /confirm: ask\.file === 'rollover-primary-off' \? `rollover-resume:\$\{home\.id\}:primary`/);
  assert.match(html, /api\.run\('rollover-stop', scope === 'primary' \? \{ scope: 'primary', homes \} : \{\}\)/);
  const harness = rolloverHarness({ data: { homes: [rolloverHome({ files: ROLLOVER_FILES.map(name => (name.startsWith('rollover-primary') ? { name, state: 'regular', capability: 'read', origin: 'page' } : { name, state: 'absent', capability: 'read' })) })], unregistered_homes: 0, platform_supported: true } });
  const card = harness.rolloverCard();
  assert.match(card, /data-ro-undo="rollover-primary-live"[^>]*>Remove<\/button>/);
  assert.match(card, /data-ro-undo="rollover-primary-off"[^>]*>Resume<\/button>/);
  harness.rollover.confirm = { kind: 'undo', home: 'ha02f1cb9', file: 'rollover-primary-off' };
  assert.match(harness.rolloverCard(), /Turn the primary rollover back on in fm-homes\/main\?[^]*primary off file this page made/);
});

test('rollover card: the page names only the rollover actions of this slice and builds every token itself', () => {
  const names = [...new Set((html.match(/api\.run\('rollover-[a-z-]+'|runRollover\('rollover-[a-z-]+'/g) || []).map(item => item.replace(/.*'(rollover-[a-z-]+)'/, '$1')))].sort();
  assert.deepEqual(names, ['rollover-arm', 'rollover-preview', 'rollover-primary-arm', 'rollover-primary-prepare', 'rollover-state', 'rollover-stop', 'rollover-undo']);
  assert.deepEqual(html.match(/handoff-restart[^ ]{0,8}/g), ['handoff-restart-command'], 'the only handoff-restart name in the page is the server action that builds the command');
  assert.match(html, /api\.run\('rollover-stop', scope === 'primary' \? \{ scope: 'primary', homes \} : \{\}\)/, 'Stop sends only its scope and homes: no confirm, no typed text');
  assert.match(html, /const runStop = async \(scope, homes\) => \{\s*if \(rollover\.stopping\) return;/, 'Stop does not wait for another request, and a second click while one Stop runs is ignored');
  assert.match(html, /: `rollover-resume:\$\{home\.id\}` \}/, 'removing the off file carries the resume token');
  assert.match(html, /confirm: rolloverToken\(home\.id, ask\.which, ids\)/);
  assert.match(html, /\$\{body\}\$\{rolloverCard\(\)\}/, 'the card sits under the sessions table');
  assert.match(html, /if \(!rollover\.data && !rollover\.error && !rollover\.loading\) loadRollover\(\)/);
  assert.equal(/rollover[A-Za-z.]*\.(pick|confirm)\s*=\s*[^=].*localStorage/.test(html), false, 'nothing about a pending change is remembered across a reload');
  assert.equal(/navigator\.clipboard[^;]*rollover/.test(html), false);
});

test('the archive group has its own tab, and the Archives tab no longer holds the group card', () => {
  assert.match(html, /data-view="group"[^>]*>Archive group</);
  const group = html.slice(html.indexOf('<section id="group-section"'), html.indexOf('<section id="archives-section"'));
  assert.match(group, /id="batches"/);
  const archives = html.slice(html.indexOf('<section id="archives-section"'), html.indexOf('</main>'));
  assert.equal(archives.includes('id="batches"'), false, 'the group card is not on the Archives tab');
  assert.match(html, /document\.querySelector\('#group-section'\)\.hidden = state\.view !== 'group'/);
  assert.match(html, /VIEW_BADGES = \{[^}]*group:/);
});

test('the archive group card says it is one group per session that holds only archived workspaces', () => {
  const card = html.slice(html.indexOf('const batchTitle'), html.indexOf('document.querySelector(\'#batches\').addEventListener'));
  assert.match(card, /Archive group · \$\{batch\.herdr_session\}/);
  assert.match(card, /One group per session, holding only workspaces that are still archived/);
  assert.equal(/\[counts\.restored, 'restored'\]|\[counts\.deleted, 'deleted'\]/.test(card), false, 'restored and deleted members are not in the group, so they are not counted');
});

test('a tab shows a copy-only cd command for each working folder, quoted when the path needs it', () => {
  const view = html.slice(html.indexOf('const shellQuote'), html.indexOf('const workspaceView'));
  assert.match(view, /cd \$\{shellQuote\(folder\.path\)\}/);
  assert.equal(/api\.run/.test(view), false, 'showing a folder never calls the server');
  // Run the two helpers on real values.
  const code = view.slice(0, view.indexOf('// One line per distinct working folder'));
  const { shellQuote, folderCommand } = new Function(code + '; return { shellQuote, folderCommand };')();
  const root = '/Users/someone/.treehouse/firstmate-0b1c2d/3/firstmate/state/.treehouse/personal-3e4f5a/5/personal';
  assert.equal(folderCommand({ path: root }), 'cd ' + root);
  assert.equal(folderCommand({ path: '/Users/someone/My Work/it\'s' }), "cd '/Users/someone/My Work/it'\\''s'");
  assert.equal(folderCommand({ path: '/tmp/a;rm -rf x' }), "cd '/tmp/a;rm -rf x'");
  assert.equal(folderCommand({ path: 'relative/path' }), '');
  assert.equal(folderCommand({ path: '/tmp/a\nrm x' }), '');
  assert.equal(folderCommand({}), '');
  assert.match(view, /agent works in/);
  assert.match(view, /shell folder/);
});

test('with no archive group yet, adding tabs starts it, confirmed by the session name, copy-only', () => {
  const panel = html.slice(html.indexOf('const TAB_MODES'), html.indexOf('const archiveTabKey'));
  assert.match(panel, /!batchChoices\.length && SESSION_NAME_PATTERN\.test\(data\.herdr_session/);
  assert.match(panel, /add-tabs-to-batch \$\{tabArgs\}`/);
  assert.match(panel, /--execute --confirm \$\{newGroupSession\}/);
  assert.equal(/api\.run/.test(panel), false, 'the panel never calls the server');
});

test('a tab shows a copy button for each verified agent session id, and copying the id never calls the server', () => {
  const view = html.slice(html.indexOf('// One line per agent in the tab whose client session id is verified'), html.indexOf('const tabView'));
  assert.match(view, /Copy session id/);
  assert.match(view, /data-command="\$\{escapeHtml\(item\.session_id\)\}" data-copied="Session id copied"/);
  assert.equal(/api\.run/.test(view), false, 'showing a session id never calls the server');
  assert.match(html, /copy\(button\.dataset\.command, button\.dataset\.copied\)/);
  const { agentSessionsView } = new Function('escapeHtml', view + '; return { agentSessionsView };')(value => String(value));
  const id = '11111111-2222-4333-8444-555555555555';
  const one = agentSessionsView({ pane_count: 1, agent_sessions: [{ pane_id: 'w9Z:p1', client: 'claude', session_id: id }] });
  assert.match(one, /claude session/);
  assert.match(one, new RegExp('data-command="' + id + '"'));
  assert.equal(one.includes('w9Z:p1'), false, 'a one-pane tab does not need the pane id');
  const many = agentSessionsView({ pane_count: 2, agent_sessions: [{ pane_id: 'w9Z:p2', client: 'codex', session_id: id }] });
  assert.match(many, /w9Z:p2/);
  // Anything that is not a well-formed id is not offered for copying.
  assert.equal(agentSessionsView({ pane_count: 1, agent_sessions: [{ pane_id: 'w9Z:p1', client: 'claude', session_id: 'claude --resume x' }] }), '');
  assert.equal(agentSessionsView({ pane_count: 1 }), '');
});

function memberTabHelpers(context = { data: null }, archiveContext = { rows: new Map() }, stateExtra = {}) {
  const line = name => html.split('\n').find(row => row.trim().startsWith('const ' + name + ' = ')).trim();
  const view = html.slice(html.indexOf('const ARCHIVE_ID_PATTERN'), html.indexOf('const batchMemberView'));
  const leaderRules = html.slice(html.indexOf('const LEADER_WORKSPACE_LABEL = '), html.indexOf('const archiveTabKey = '));
  const plural = (count, one) => `${count} ${count === 1 ? one : one + 's'}`;
  const escapeHtml = value => String(value).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
  return new Function('escapeHtml', 'plural', 'state', 'context', 'archiveContext', [toolBlock(), line('SESSION_NAME_PATTERN'), line('TAB_ID_PATTERN'), line('WORKSPACE_ID_PATTERN'), line('archiveTabKey'), line('percentLevel'), leaderRules, view, 'return { memberPickKeys, memberTabsView, memberTabCommand, groupDestinations, groupTabDestination, groupLeaderDestination, archivedContextPill };'].join('\n'))(escapeHtml, plural, { groupTabDestinations: {}, selectedGroupTabs: new Set(), data: { organizer_command: ORGANIZER }, ...stateExtra }, context, archiveContext);
}

test('the archive group lists each archived workspace\'s tabs by name, with their pane counts', () => {
  const { memberTabsView } = memberTabHelpers();
  const out = memberTabsView({ workspace_label: 'demo', archive_id: 'a', tabs: [{ id: 'w9J:t2', label: 'leader-demo', pane_count: 1 }, { id: 'w9J:t3', label: '<b>x</b>', pane_count: 2 }] });
  assert.match(out, /leader-demo/);
  assert.match(out, /1 pane/);
  assert.match(out, /2 panes/);
  assert.equal(out.includes('<b>x</b>'), false, 'tab names are escaped');
  assert.equal(memberTabsView({ tabs: [] }), '');
  assert.equal(memberTabsView({}), '');
  assert.match(html, /\$\{flag\}<\/div>\$\{memberTabsView\(member, session, destination, batchId\)\}/);
});

test('the archive group shows how full each archived session\'s context was, from the gauge, before it is restored', () => {
  const data = { thresholds: { warn: 35, high: 60 }, rows: [
    { id: 'abcdef12', percent: 41.5, estimated: false },
    { id: 'abcdef12', percent: 12, estimated: false },
    { id: '99999999', percent: 70, estimated: true },
    { id: 'aaaaaaaa', percent: null, estimated: true },
  ] };
  const { archivedContextPill, memberTabsView } = memberTabHelpers({ data });
  assert.match(archivedContextPill({ agent_session_prefixes: ['abcdef12'] }), /pill warn[^>]*>41\.5%</, 'the fullest record of the session, amber from the warn threshold');
  assert.match(archivedContextPill({ agent_session_prefixes: ['99999999'] }), /pill bad[^>]*>~70%</, 'an estimate is marked and red from the high threshold');
  assert.equal(archivedContextPill({ agent_session_prefixes: ['aaaaaaaa'] }), '', 'no percent, no pill');
  assert.equal(archivedContextPill({ agent_session_prefixes: ['zzzzzzzz'] }), '', 'no gauge record, no pill');
  assert.equal(archivedContextPill({}), '');
  assert.match(memberTabsView({ workspace_label: 'w', archive_id: 'a', tabs: [{ id: 'w9J:t2', label: 'x', pane_count: 1, agent_session_prefixes: ['abcdef12'] }] }), /41\.5%/);
  assert.equal(memberTabHelpers().archivedContextPill({ agent_session_prefixes: ['abcdef12'] }), '', 'nothing before the gauge has been read');
  // A session the gauge does not know is read from its transcript; the gauge's own row still wins when both exist.
  const fromTranscript = memberTabHelpers({ data }, { rows: new Map([['zzzzzzzz', { id: 'zzzzzzzz', percent: 52, estimated: true }], ['abcdef12', { id: 'abcdef12', percent: 99, estimated: true }]]) }).archivedContextPill;
  assert.match(fromTranscript({ agent_session_prefixes: ['zzzzzzzz'] }), /pill warn[^>]*>~52%</);
  assert.match(fromTranscript({ agent_session_prefixes: ['abcdef12'] }), />41\.5%</, 'the gauge row wins');
  assert.match(html, /api\.run\('archive-context', \{ prefixes: wanted \}\)/);
  assert.match(html, /if \(state\.view === 'group'\) loadArchiveContext\(data\)/);
  assert.match(html, /state\.view === 'group' && !context\.data && !context\.loading\) loadContext\(\)/, 'opening the group reads the gauge');
});

test('the archive group offers a copy-only command that removes tabs held twice, and only when there are some', () => {
  const view = html.slice(html.indexOf('const batchView'), html.indexOf('const batchesView'));
  assert.match(view, /dedupe-group --batch \$\{id\} --execute --confirm \$\{id\}/);
  assert.match(view, /valid && duplicates\.length \? `<button class="danger"/, 'the button appears only when the snapshot lists duplicates');
  assert.ok(view.includes('escapeHtml(item.label)'), 'tab names are escaped');
  assert.match(view, /ARCHIVE_ID_PATTERN\.test\(item\.archive_id/, 'only well-formed ids are listed');
});

test('tabs picked inside the archive group restore into one workspace, one command per archive', () => {
  const key = (archive, tab) => `${archive}::${tab}`;
  const archiveA = '20261014-101500-demo';
  const archiveB = '20261014-101600-ops';
  const state = { groupTabDestinations: {}, groupPanelDestinations: {}, selectedGroupTabs: new Set([key(archiveA, 'w9J:t2'), key(archiveA, 'w9J:t4'), key(archiveB, 'w8K:t2')]), selectedGroupBatch: 'batch-20261014-101500' };
  const helpers = (stateValue = state) => {
    const line = name => html.split('\n').find(row => row.trim().startsWith('const ' + name + ' = ')).trim();
    const view = html.slice(html.indexOf('const groupPanelView'), html.indexOf('const archivedTabView'));
    const groupView = html.slice(html.indexOf('const ARCHIVE_ID_PATTERN'), html.indexOf('const memberTabsView'));
    const leaderRules = html.slice(html.indexOf('const LEADER_WORKSPACE_LABEL = '), html.indexOf('const archiveTabKey = '));
    const escapeHtml = value => String(value).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
    return new Function('escapeHtml', 'state', [toolBlock(), line('SESSION_NAME_PATTERN'), line('TAB_ID_PATTERN'), line('WORKSPACE_ID_PATTERN'), line('archiveTabKey'), leaderRules, groupView, view, 'return { groupPanelView };'].join('\n'))(escapeHtml, stateValue);
  };
  const tab = (id, unresumable = 0) => ({ id, label: id, pane_count: 1, resumable_agent_count: 1, unresumable_agent_count: unresumable });
  const batch = { batch_id: 'batch-20261014-101500', herdr_session: 'demo', members: [
    { archive_id: archiveA, status: 'archived', tabs: [tab('w9J:t2'), tab('w9J:t3'), tab('w9J:t4')] },
    { archive_id: archiveB, status: 'archived', tabs: [tab('w8K:t2')] },
  ] };
  const data = { organizer_command: ORGANIZER, herdr_session: 'demo', workspaces: [{ id: 'w9Z', label: 'one' }, { id: 'w9Y', label: 'two' }], batches: [batch] };
  const out = helpers().groupPanelView(data);
  assert.match(out, /3 selected/);
  const command = out.match(/class="primary"[^>]*data-command="([^"]*)"/)[1];
  const parts = command.split(' &amp;&amp; ');
  assert.equal(parts.length, 2, 'one restore per archive that gives up tabs');
  assert.equal(parts[0], `${ORGANIZER} --session demo restore-tabs --archive ${archiveA} --tab w9J:t2 --tab w9J:t4 --to-workspace w9Z --execute --confirm ${archiveA}`);
  assert.match(parts[1], new RegExp(`--archive ${archiveB} --tab w8K:t2 --to-workspace w9Z --execute --confirm ${archiveB}$`));
  // A tab with an unverified agent session blocks the whole command and says why.
  const blocked = helpers({ ...state, selectedGroupTabs: new Set([key(archiveA, 'w9J:t2')]) }).groupPanelView({ ...data, batches: [{ ...batch, members: [{ ...batch.members[0], tabs: [tab('w9J:t2', 1)] }] }] });
  assert.match(blocked, /data-command=""/);
  assert.match(blocked, /not verified/);
  // No selection, no panel; a group of another session has no destination.
  assert.equal(helpers({ ...state, selectedGroupTabs: new Set() }).groupPanelView(data), '');
  assert.match(helpers({ ...state, groupTabDestinations: {} }).groupPanelView({ ...data, herdr_session: 'other' }), /data-command=""/);
  assert.match(html, /document\.querySelector\('#move-panel'\)\.innerHTML = state\.view === 'archives' \? restorePanelView\(data\) : state\.view === 'group' \? groupPanelView\(data\)/);
});

test('the group panel never defaults an ordinary tab into leader-space and sends leader tabs only there', () => {
  const key = (archive, tab) => `${archive}::${tab}`;
  const archiveId = '20261014-101500-demo';
  const panel = (labels, workspaces) => {
    const line = name => html.split('\n').find(row => row.trim().startsWith('const ' + name + ' = ')).trim();
    const escapeHtml = value => String(value).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
    const tabs = labels.map((label, index) => ({ id: `w9J:t${index + 2}`, label, pane_count: 1, resumable_agent_count: 1, unresumable_agent_count: 0 }));
    const state = { groupTabDestinations: {}, groupPanelDestinations: {}, selectedGroupBatch: 'batch-20261014-101500', selectedGroupTabs: new Set(tabs.map(tab => key(archiveId, tab.id))) };
    const view = new Function('escapeHtml', 'state', [toolBlock(), line('SESSION_NAME_PATTERN'), line('TAB_ID_PATTERN'), line('WORKSPACE_ID_PATTERN'), line('archiveTabKey'), html.slice(html.indexOf('const LEADER_WORKSPACE_LABEL = '), html.indexOf('const archiveTabKey = ')), html.slice(html.indexOf('const ARCHIVE_ID_PATTERN'), html.indexOf('const memberTabsView')), html.slice(html.indexOf('const groupPanelView'), html.indexOf('const archivedTabView')), 'return { groupPanelView };'].join('\n'))(escapeHtml, state);
    const data = { organizer_command: ORGANIZER, herdr_session: 'demo', workspaces, batches: [{ batch_id: 'batch-20261014-101500', herdr_session: 'demo', members: [{ archive_id: archiveId, status: 'archived', workspace_label: 'demo (selected tabs)', tabs }] }] };
    return view.groupPanelView(data);
  };
  // leader-space is the first open workspace on the operator's machine.
  const workspaces = [{ id: 'wBK', label: 'leader-space' }, { id: 'wA8', label: 'demo' }, { id: 'wB1', label: 'ops' }];
  const ordinary = panel(['shell', 'claude'], workspaces);
  assert.match(ordinary, /--to-workspace wA8 /, 'the open workspace named like the archive is the default');
  assert.equal(ordinary.includes('wBK'), false, 'leader-space is not even listed for ordinary tabs');
  assert.match(panel(['shell'], [workspaces[0], workspaces[2]]), /--to-workspace wB1 /, 'without a name match, the first workspace that is not leader-space');
  const leaders = panel(['leader-demo', 'big-boss'], workspaces);
  assert.match(leaders, /--to-workspace wBK /);
  assert.equal(leaders.includes('wA8'), false, 'leader tabs are offered only leader-space');
  const mixed = panel(['leader-demo', 'shell'], workspaces);
  assert.match(mixed, /data-command=""/, 'a mixed selection builds no command');
  assert.match(mixed, /Leader tabs and other tabs cannot go into one workspace/);
  assert.match(panel(['leader-demo'], [workspaces[1]]), /no leader-space workspace is open/);
});

test('a leader tab in the group has its own resume button aimed at leader-space, an ordinary tab follows the picker', () => {
  const batch = { batch_id: 'batch-20261014-101500', herdr_session: 'demo' };
  const data = { organizer_command: ORGANIZER, herdr_session: 'demo', batches: [batch], workspaces: [{ id: 'wBK', label: 'leader-space' }, { id: 'wA8', label: 'demo' }] };
  const { memberTabsView, groupLeaderDestination } = memberTabHelpers({ data: null }, { rows: new Map() }, { data });
  assert.equal(groupLeaderDestination(batch.batch_id), 'wBK');
  assert.equal(groupLeaderDestination('unknown-batch'), '');
  const member = { archive_id: '20261014-101500-demo', status: 'archived', workspace_label: 'demo', tabs: [
    { id: 'w9J:t2', label: 'leader-demo', pane_count: 1, resumable_agent_count: 1, unresumable_agent_count: 0 },
    { id: 'w9J:t3', label: 'shell', pane_count: 1, resumable_agent_count: 1, unresumable_agent_count: 0 },
  ] };
  const out = memberTabsView(member, ' --session demo', 'wA8', batch.batch_id);
  assert.match(out, /--tab w9J:t2 --to-workspace wBK /, 'the leader tab goes to leader-space');
  assert.match(out, /--tab w9J:t3 --to-workspace wA8 /, 'the other tab goes where the picker says');
  const noLeaderSpace = memberTabHelpers({ data: null }, { rows: new Map() }, { data: { ...data, workspaces: [data.workspaces[1]] } });
  const blocked = noLeaderSpace.memberTabsView(member, ' --session demo', 'wA8', batch.batch_id);
  assert.equal(blocked.includes('--tab w9J:t2'), false, 'no leader-space open: the leader tab gets no command');
  assert.match(blocked, /no leader-space workspace is open/);
});

test('per-tab resume buttons go to the member\'s own open workspace unless the picker was used, and never to an unrelated one', () => {
  const batch = { batch_id: 'batch-20261014-101500', herdr_session: 'demo' };
  const data = { organizer_command: ORGANIZER, herdr_session: 'demo', batches: [batch], workspaces: [{ id: 'wBK', label: 'leader-space' }, { id: 'wBV', label: 'Herdr-Fix' }, { id: 'wCG', label: 'BX-43' }] };
  const { memberTabsView } = memberTabHelpers({ data: null }, { rows: new Map() }, { data });
  const tab = { id: 'w9J:t3', label: 'shell', pane_count: 1, resumable_agent_count: 1, unresumable_agent_count: 0 };
  const member = label => ({ archive_id: '20261014-101500-demo', status: 'archived', workspace_label: label, tabs: [tab] });
  assert.match(memberTabsView(member('BX-43 (selected tabs) (selected tabs)'), ' --session demo', '', batch.batch_id), /--tab w9J:t3 --to-workspace wCG /, 'the open workspace named like the archive');
  assert.match(memberTabsView(member('Herdr-Fix'), ' --session demo', '', batch.batch_id), /--to-workspace wBV /, 'another member in the same group goes to its own');
  assert.match(memberTabsView(member('BX-43'), ' --session demo', 'wBV', batch.batch_id), /--to-workspace wBV /, 'a workspace picked by the user wins');
  const none = memberTabsView(member('closed-one'), ' --session demo', '', batch.batch_id);
  assert.equal(none.includes('--to-workspace'), false, 'no workspace carries the name: no command, not the first workspace');
  assert.match(none, /Pick one in &quot;Resume tabs into&quot;/);
});

test('the group panel works out the default again for each selection and forgets a choice when the selection ends', () => {
  const key = (archive, tab) => `${archive}::${tab}`;
  const bx43 = '20261014-101500-bx43';
  const fix = '20261014-101600-fix';
  const line = name => html.split('\n').find(row => row.trim().startsWith('const ' + name + ' = ')).trim();
  const escapeHtml = value => String(value).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
  const tab = id => ({ id, label: 'shell', pane_count: 1, resumable_agent_count: 1, unresumable_agent_count: 0 });
  const batch = { batch_id: 'batch-20261014-101500', herdr_session: 'demo', members: [
    { archive_id: bx43, status: 'archived', workspace_label: 'BX-43 (selected tabs)', tabs: [tab('w1:t2')] },
    { archive_id: fix, status: 'archived', workspace_label: 'Herdr-Fix', tabs: [tab('w2:t2')] },
  ] };
  const data = { organizer_command: ORGANIZER, herdr_session: 'demo', workspaces: [{ id: 'wBK', label: 'leader-space' }, { id: 'wBV', label: 'Herdr-Fix' }, { id: 'wCG', label: 'BX-43' }], batches: [batch] };
  const state = { groupTabDestinations: {}, groupPanelDestinations: {}, selectedGroupBatch: batch.batch_id, selectedGroupTabs: new Set() };
  const { groupPanelView } = new Function('escapeHtml', 'state', [toolBlock(), line('SESSION_NAME_PATTERN'), line('TAB_ID_PATTERN'), line('WORKSPACE_ID_PATTERN'), line('archiveTabKey'), html.slice(html.indexOf('const LEADER_WORKSPACE_LABEL = '), html.indexOf('const archiveTabKey = ')), html.slice(html.indexOf('const ARCHIVE_ID_PATTERN'), html.indexOf('const memberTabsView')), html.slice(html.indexOf('const groupPanelView'), html.indexOf('const archivedTabView')), 'return { groupPanelView };'].join('\n'))(escapeHtml, state);
  state.selectedGroupTabs = new Set([key(fix, 'w2:t2')]);
  assert.match(groupPanelView(data), /--to-workspace wBV /, 'first selection: the second member\'s workspace');
  state.selectedGroupTabs = new Set([key(bx43, 'w1:t2')]);
  assert.match(groupPanelView(data), /--to-workspace wCG /, 'second selection in the same group: its own workspace, not the first one\'s');
  assert.deepEqual(state.groupPanelDestinations, {}, 'rendering stores nothing');
  state.groupPanelDestinations[batch.batch_id] = 'wBV';
  assert.match(groupPanelView(data), /--to-workspace wBV /, 'a choice the user made stays while the selection lasts');
  state.selectedGroupTabs = new Set();
  assert.equal(groupPanelView(data), '');
  assert.deepEqual(state.groupPanelDestinations, {}, 'the choice ends with the selection');
  state.selectedGroupTabs = new Set([key(bx43, 'w1:t2')]);
  assert.match(groupPanelView(data), /--to-workspace wCG /, 'the next selection starts from its own default again');
});

test('the snapshot restore buttons are disabled when any snapshot member was captured after the last boot, with a deliberate way around it', () => {
  const start = html.indexOf('const snapshotNotRebooted = ');
  const vm = require('node:vm');
  const { snapshotNotRebooted } = vm.runInNewContext(`${html.slice(start, html.indexOf('const NOT_REBOOTED_REASON'))}; ({ snapshotNotRebooted })`, {});
  const boot = '2026-10-25T00:00:00Z';
  const archives = [{ archive_id: 'a1', created_at: '2026-10-25T02:00:00Z' }, { archive_id: 'a2', created_at: '2026-10-24T20:00:00Z' }, { archive_id: 'a3', created_at: 'not a time' }];
  assert.equal(snapshotNotRebooted([{ archive_id: 'a1' }], archives, boot), true, 'captured after boot: the workspaces are still open');
  assert.equal(snapshotNotRebooted([{ archive_id: 'a2' }], archives, boot), false, 'captured before boot: the restart happened');
  assert.equal(snapshotNotRebooted([{ archive_id: 'a1' }, { archive_id: 'a2' }], archives, boot), true, 'one member left over from before the boot does not switch the guard off');
  assert.equal(snapshotNotRebooted([{ archive_id: 'a2' }, { archive_id: 'a3' }, { archive_id: 'missing' }], archives, boot), false, 'unreadable times add nothing');
  assert.equal(snapshotNotRebooted([{ archive_id: 'a3' }], archives, boot), false, 'an unreadable time never blocks');
  assert.equal(snapshotNotRebooted([{ archive_id: 'missing' }], archives, boot), false, 'a member with no archive never blocks');
  assert.equal(snapshotNotRebooted([{ archive_id: 'a1' }], archives, undefined), false, 'no boot time never blocks');
  assert.equal(snapshotNotRebooted([], archives, boot), false);
  assert.match(html, /snapshotCount && notRebooted \? `<button class="primary" type="button" disabled/, 'the primary button is disabled with the reason');
  assert.match(html, /Copy anyway \(computer not restarted\)/, 'a Herdr-only restart can still copy the command, on purpose');
});

test('the archive group can select every tab of one archived workspace at once, and a stacked mark reads once', () => {
  const { memberPickKeys } = memberTabHelpers();
  const archiveId = '20261014-101500-demo';
  const tab = id => ({ id, label: id, pane_count: 1 });
  assert.deepEqual(memberPickKeys({ archive_id: archiveId, status: 'archived', tabs: [tab('w9J:t2'), tab('w9J:t3'), { id: 'bad id', label: 'x' }, { id: 'w9J:t4', label: '' }] }),
    [`${archiveId}::w9J:t2`, `${archiveId}::w9J:t3`], 'only well-formed, named tabs can be picked');
  assert.deepEqual(memberPickKeys({ archive_id: archiveId, status: 'restored', tabs: [tab('w9J:t2')] }), [], 'a restored workspace offers nothing');
  assert.deepEqual(memberPickKeys({ archive_id: 'bad id', status: 'archived', tabs: [tab('w9J:t2')] }), []);
  assert.match(html, /pickKeys\.length > 1 \? `<button type="button" class="small-btn" data-select-group-member=/, 'a workspace with one tab needs no shortcut');
  const tidy = new Function(html.split('\n').find(row => row.trim().startsWith('const tidyLabel = ')).trim() + '\nreturn tidyLabel;')();
  assert.equal(tidy('leader-space (selected tabs) (selected tabs)'), 'leader-space (selected tabs)');
  assert.equal(tidy('crew'), 'crew');
  assert.equal(tidy(null), '');
});

test('context view: only sessions with a live pane are listed', () => {
  const view = html.slice(html.indexOf('const renderContext'), html.indexOf('const copyHandoff'));
  assert.match(view, /allRows\.filter\(row => row\.pane_id\)/);
});

test('an archived workspace in the group offers to resume one tab into an open workspace', () => {
  const { memberTabsView, memberTabCommand, groupDestinations, groupTabDestination } = memberTabHelpers();
  const archiveId = '20261014-101500-demo';
  const member = { archive_id: archiveId, status: 'archived', workspace_label: 'demo', tabs: [
    { id: 'w9J:t2', label: 'demo-shell', pane_count: 1, resumable_agent_count: 1, unresumable_agent_count: 0 },
    { id: 'w9J:t3', label: 'unverified', pane_count: 1, resumable_agent_count: 0, unresumable_agent_count: 1 },
  ] };
  assert.equal(memberTabCommand(member, member.tabs[0], ' --session demo', 'w9Z'),
    `${ORGANIZER} --session demo restore-tab --archive ${archiveId} --tab w9J:t2 --to-workspace w9Z --execute --confirm ${archiveId}`);
  const out = memberTabsView(member, ' --session demo', 'w9Z');
  assert.match(out, /--tab w9J:t2 --to-workspace w9Z/);
  assert.equal(out.includes('--tab w9J:t3'), false, 'a tab with an unverified agent session gets no command');
  assert.match(out, /disabled/);
  // Nothing is offered without a destination, for a workspace that is no longer archived, or for odd ids.
  assert.equal(memberTabCommand(member, member.tabs[0], '', ''), '');
  assert.equal(memberTabCommand({ ...member, status: 'restored' }, member.tabs[0], '', 'w9Z'), '');
  assert.equal(memberTabCommand(member, { id: 'w9J:t2; rm -rf x', label: 'x' }, '', 'w9Z'), '');
  assert.equal(memberTabCommand(member, member.tabs[0], '', 'w9Z; rm'), '');
  assert.equal(memberTabCommand({ ...member, archive_id: 'bad id' }, member.tabs[0], '', 'w9Z'), '');
  assert.equal(memberTabsView({ ...member, status: 'restored' }, '', 'w9Z').includes('Copy resume tab'), false);
  // Only open workspaces of the group's own session are offered.
  const data = { herdr_session: 'demo', workspaces: [{ id: 'w9Z', label: 'one' }, { id: 'w9Y', label: 'two' }] };
  assert.equal(groupDestinations({ herdr_session: 'demo' }, data).length, 2);
  assert.deepEqual(groupDestinations({ herdr_session: 'other' }, data), []);
  assert.equal(groupTabDestination({ batch_id: 'b1' }, data.workspaces), '', 'nothing chosen: the picker does not decide, each tab uses its own workspace');
});

test('context view: read-only, fetched through the organizer API, and escapes what it prints', () => {
  const view = html.slice(html.indexOf('// ---- Context view'), html.indexOf('// ---- Snapshot-backed views'));
  assert.match(view, /api\.run\('context-gauge'\)/);
  assert.equal(/fetch\(|confirm:|data-command/.test(view), false, 'no raw fetch, no write token, no copied command');
  assert.match(view, /api\.run\('leader-space'\)/);
  for (const field of ['row.map', 'row.kind', 'row.id', 'row.title', 'row.herdr_session', 'row.pane_id', 'row.busy', 'row.leader.label', 'row.problem.label', 'row.problem.state', 'pane.herdr_session', 'pane.pane_id', 'item.label', 'item.state', 'item.herdr_session', 'item.pane_id']) assert.match(view, new RegExp(`escapeHtml\\(${field.replace('.', '\\.')}`), field);
  assert.match(view, /escapeHtml\(sessionName\(row\)\)/, 'the tab label is printed escaped');
  assert.match(html, /data-view="context"/);
});

test('context view: the Claude plan rail reads through plan-usage only, prints escaped, and never states a run-out the window outlasts', () => {
  const view = html.slice(html.indexOf('// ---- Context view'), html.indexOf('// ---- Snapshot-backed views'));
  assert.match(view, /api\.run\('plan-usage', fresh \? \{ fresh: true \} : \{\}\)/);
  for (const field of ['planName(item)', 'plan.error', 'words', 'name', 'note.text', 'reset']) assert.ok(view.includes(`escapeHtml(${field}`), field);
  assert.match(view, /Date\.parse\(item\.projected_exhausted_at\) < Date\.parse\(item\.resets_at\)/, 'a run-out after the reset is not a run-out');
  assert.equal(/plan-reload|codex-reload/.test(html), false, 'one control re-reads everything: the two lower buttons are gone');
  assert.match(view, /document\.activeElement === document\.body\) document\.querySelector\('#context-reload'\)\.focus\(\)/, 'focus is given back only when it was lost, never taken from where the person moved it');
  assert.match(view, /querySelector\('#context-reload'\)\.addEventListener\('click', \(\) => \{ context\.refocus = true; refreshAll\(\); \}\)/, 'the one control runs refreshAll');
});

// The page's own rail code (from the thresholds to the Codex row), run on the states the server can send. `plan` is the page's own
// state object, so each case sets it the way loadPlan does.
const planRailFor = (plan) => {
  const vm = require('node:vm');
  const escape = html.slice(html.indexOf('const escapeHtml'), html.indexOf('\n', html.indexOf('const escapeHtml')));
  const rail = html.slice(html.indexOf('const PLAN_WARN'), html.indexOf('// Credits read like'));
  return vm.runInNewContext(`${escape}\nconst plan = ${JSON.stringify({ loading: false, checkedAt: CHECKED, error: '', data: null, ...plan })};\n${rail}\nplanRail();`, {});
};
// The time a read finished in these cases is now, so its stamp reads as a clock time and never as a weekday.
const CHECKED = new Date().toISOString();
const clock = (iso) => new Date(iso).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });
const stampsOf = (markup) => [...markup.matchAll(/<span class="updated plan-stamp([^"]*)">([^<]*)<\/span>/g)].map((match) => [match[1].trim(), match[2]]);
const planWindows = (session, week, fable) => [
  { id: 'five_hour', label: 'Current session', percent_used: session, resets_at: new Date(Date.now() + 76 * 60000).toISOString(), elapsed_percent: 70, pace: 'behind', projected_exhausted_at: null },
  { id: 'seven_day', label: 'Current week', percent_used: week, resets_at: new Date(Date.now() + 3 * 86400000).toISOString(), elapsed_percent: 40, pace: 'ahead', projected_exhausted_at: null },
  { id: 'model:fable', label: 'Current week (Fable)', percent_used: fable, resets_at: new Date(Date.now() + 3 * 86400000).toISOString(), elapsed_percent: 40, pace: 'behind', projected_exhausted_at: null },
];

test('context view: every Claude account gets its own labelled line of the same chips and its own stamp, and one failing account shows only on its own line', () => {
  const markup = planRailFor({ data: { read_at: null, accounts: [
    { label: 'work', ok: true, windows: planWindows(6, 77, 0), read_at: CHECKED },
    { label: 'personal', ok: false, code: 'plan_needs_approval', reason: 'Needs a one-time Keychain approval: run CLAUDE_CONFIG_DIR="$HOME/.claude-personal" quota-axi --provider claude --allow-keychain-prompt in a terminal, choose Always Allow, then refresh.' },
    { label: 'personal 2', ok: true, windows: planWindows(88, 91, 12) },
  ] } });
  assert.deepEqual([...markup.matchAll(/<span class="plan-name">([^<]*)<\/span>/g)].map((match) => match[1]), ['work', 'personal', 'personal 2']);
  const lines = markup.split('<span class="plan-name">').slice(1);
  assert.equal(lines.length, 3);
  for (const index of [0, 2]) {
    assert.deepEqual([...lines[index].matchAll(/<\/span>(Session|Week \(Fable\)|Week) <b>(\d+)%<\/b>/g)].map((match) => `${match[1]} ${match[2]}`), index === 0 ? ['Session 6', 'Week 77', 'Week (Fable) 0'] : ['Session 88', 'Week 91', 'Week (Fable) 12'], 'the same three chips, with their own numbers');
  }
  assert.match(lines[0], /plan-ahead">ahead</, 'the pace tag is kept');
  assert.match(lines[2], /plan-chip bad"[^>]*><span class="plan-dot"><\/span>Session <b>88%/, 'the thresholds are kept: red from 85');
  assert.match(lines[2], /class="plan-chip " title="[^"]*"><span class="plan-dot"><\/span>Week \(Fable\) <b>12%/, 'under 70 has no tone class');
  assert.match(lines[1], /plan-chip warn" title="Needs a one-time Keychain approval[^"]*"><span class="plan-dot"><\/span>unavailable<\/span><span class="plan-why">Needs a one-time Keychain approval: run CLAUDE_CONFIG_DIR=&quot;\$HOME\/\.claude-personal&quot; quota-axi/, 'the reason is on that account\'s line, escaped');
  assert.equal(/Session|Week/.test(lines[1]), false, 'a failing account has no chips of its own');
  // Every account says when it was read, or that its read failed: the same column, one stamp a line, and no button on any of them.
  assert.deepEqual(stampsOf(markup), [['', `read ${clock(CHECKED)}`], ['failed', `failed ${clock(CHECKED)}`], ['', `read ${clock(CHECKED)}`]]);
  for (const line of lines) assert.equal((line.match(/plan-stamp/g) || []).length, 1);
  assert.equal(/<button/.test(markup), false);
  assert.match(markup, /^<div class="plan-accounts" id="plan-card"><div class="plan-row"><span class="plan-name">work<\/span><div class="plan-chips">/);
});

test('context view: one account reads as the single chip row it always did, with no name', () => {
  const markup = planRailFor({ data: { read_at: null, accounts: [{ label: 'work', ok: true, windows: planWindows(6, 77, 0), read_at: CHECKED }] } });
  assert.equal(markup.includes('plan-name'), false, 'no label for a lone account');
  assert.match(markup, /^<div class="plan-accounts single" id="plan-card"><div class="plan-row"><div class="plan-chips">/);
  assert.match(markup, /Session <b>6%<\/b>[\s\S]*Week <b>77%<\/b>[\s\S]*Week \(Fable\) <b>0%<\/b>/);
  assert.deepEqual(stampsOf(markup), [['', `read ${clock(CHECKED)}`]]);
  assert.equal(/<button/.test(markup), false);
  const down = planRailFor({ data: { read_at: null, accounts: [{ label: 'work', ok: false, code: 'plan_unavailable', reason: 'Could not be read (fetch failed).' }] } });
  assert.match(down, /unavailable<\/span><span class="plan-why">Could not be read \(fetch failed\)\.<\/span>/);
  assert.deepEqual(stampsOf(down), [['failed', `failed ${clock(CHECKED)}`]]);
  const old = planRailFor({ data: { read_at: null, accounts: [{ label: 'work', ok: false, code: 'plan_expired', reason: 'expired', last_read_at: new Date(Date.now() - 3 * 86400000).toISOString() }] } });
  assert.match(stampsOf(old)[0][1], new RegExp(`^failed ${clock(CHECKED)} · last good .+`), 'an older reading is dated, and only in the stamp');
  assert.equal(/<b>/.test(old), false, 'and none of its numbers is drawn');
});

test('context view: the Claude rail still says when nothing could be read at all, is loading, or has no account signed in', () => {
  const failed = planRailFor({ error: 'Claude plan usage could not be read. Is quota-axi installed and on PATH?' });
  assert.match(failed, /Claude plan unavailable[\s\S]*scope-note error plan-error">Claude plan usage could not be read/);
  assert.deepEqual(stampsOf(failed), [['failed', `failed ${clock(CHECKED)}`]]);
  assert.match(failed.slice(0, failed.indexOf('scope-note')), /plan-stamp failed/, 'the stamp closes the line and the error runs under it');
  const unread = planRailFor({ checkedAt: '' });
  assert.match(unread, /Claude plan reading…/);
  assert.deepEqual(stampsOf(unread), [['', 'not read yet']]);
  assert.match(planRailFor({ data: { read_at: null, accounts: [] } }), /No Claude account is signed in/);
  const busy = planRailFor({ loading: true, data: { read_at: null, accounts: [] } });
  assert.match(busy, /class="plan-row is-reading"/);
  assert.deepEqual(stampsOf(busy), [['reading', 'reading…']]);
  // A server that was not restarted after this change still answers with one account's bare windows: the page says so instead of waiting for a list that never comes.
  const older = planRailFor({ data: { windows: planWindows(1, 2, 3), read_at: null } });
  assert.match(older, /Claude plan unavailable[\s\S]*older than this page[\s\S]*organizer-serve\.sh --restart/);
});

test('context view: an account name or reason the server sends is printed escaped', () => {
  const markup = planRailFor({ data: { read_at: null, accounts: [
    { label: 'a<b>"c"', ok: true, windows: planWindows(1, 2, 3) },
    { label: "o'k", ok: false, code: 'plan_unavailable', reason: '<img src=x onerror=alert(1)>' },
  ] } });
  assert.equal(markup.includes('<img'), false);
  assert.equal(markup.includes('<b>"c"'), false);
  assert.match(markup, /a&lt;b&gt;&quot;c&quot;/);
  assert.match(markup, /&lt;img src=x onerror=alert\(1\)&gt;/);
});

test('context view: the Codex credit chips read through codex-credits only and print escaped', () => {
  const view = html.slice(html.indexOf('// ---- Context view'), html.indexOf('// ---- Snapshot-backed views'));
  assert.match(view, /api\.run\('codex-credits'\)/);
  for (const field of ['name', 'title', 'codex.error']) assert.ok(view.includes(`escapeHtml(${field}`), field);
  assert.match(view, /\$\{planRail\(\)\}\$\{codexRail\(\)\}/, 'the Codex row sits right under the Claude row');
  assert.equal(/auth\.json|access_token|Bearer/.test(view), false, 'the page never touches a credential');
});

test('the snapshot command needs no preview of the command that closes everything', () => {
  const start = html.indexOf('const snapshotExecuteCommand = ');
  const vm = require('node:vm');
  const { snapshotExecuteCommand } = vm.runInNewContext(`const state = { data: { organizer_command: ${JSON.stringify(ORGANIZER)} } };${toolBlock()}const SESSION_NAME_PATTERN = ${html.split('\n').find(row => row.trim().startsWith('const SESSION_NAME_PATTERN = ')).trim().replace(/^const SESSION_NAME_PATTERN = /, '').replace(/;$/, '')};${html.slice(start, html.indexOf('const archiveAllView = '))}; ({ snapshotExecuteCommand })`, {});
  const command = `${ORGANIZER} --session demo archive-all --snapshot --execute --confirm demo`;
  assert.equal(snapshotExecuteCommand(null, false, 'demo'), command, 'no preview run: built from the validated session');
  assert.equal(snapshotExecuteCommand(null, false, 'bad name; rm'), '', 'an unvalidated session builds nothing');
  assert.equal(snapshotExecuteCommand(null, false, ''), '');
  assert.equal(snapshotExecuteCommand({ commands: { snapshot: command } }, false, 'demo'), command, 'a preview that offers it wins');
  assert.equal(snapshotExecuteCommand({ commands: { snapshot: '' } }, false, 'demo'), '', 'a preview that found nothing to save offers nothing');
  assert.equal(snapshotExecuteCommand({ commands: { snapshot: command } }, true, 'demo'), '', 'a stale preview offers nothing');
});

test('archive all offers a copy-only snapshot command and the group marks snapshot members', () => {
  assert.match(html, /const canSnapshot = Boolean\(snapshotCommand\);/, 'the button is on whenever there is a command');
  assert.match(html, /Copy snapshot for restart/);
  assert.match(html, /result\?\.commands\?\.snapshot_preview/, 'it comes from the preview, with a fallback built from the session');
  assert.match(html, /Copy snapshot preview/);
  assert.match(html, /\$\{base\} --snapshot-only --resume-agents --execute --confirm \$\{id\}/, 'the group has a command that restores only the snapshot members');
  assert.match(html, /Copy restore snapshot \+ resume agents/);
  assert.match(html, /<h3>Save a snapshot before a restart<\/h3>/, 'the snapshot has its own card');
  assert.match(html, /member\.snapshot \? `<span class="pill"[^`]*>snapshot · \$\{plural\(\(member\.tabs \|\| \[\]\)\.length, 'tab'\)\}<\/span>`/, 'a snapshot member shows its tab count');
  assert.match(html, /Snapshot: \$\{plural\(snapshotCount, 'workspace'\)\} · \$\{plural\(snapshotTabs, 'tab'\)\}/, 'the group line says how many workspaces and tabs the snapshot holds');
});

test('context view: the Codex month chip reads against the limit the server sends, with the Claude amber and red lines', () => {
  const view = html.slice(html.indexOf('// ---- Context view'), html.indexOf('// ---- Snapshot-backed views'));
  assert.equal(/CODEX_MONTH_LIMIT/.test(html), false, 'the page holds no limit of its own');
  assert.match(view, /usd_per_credit: rate, month_limit: limit \} = codex\.data/, 'the limit arrives with the rate');
  assert.match(view, /const percent = item\.credits \/ limit \* 100;\s*const level = planLevel\(percent\)/);
  assert.match(view, /codexMonthChip\(month, `[^`]*`, limit\)/, 'the month chip uses the limit view and the week chip stays plain');
  assert.match(view, /Over the \$\{limit\.toLocaleString\(\)\} limit by/, 'going over the limit is said in the tooltip');
  assert.match(view, /Number\.isFinite\(limit\) \? codexMonthChip\([^\n]*, limit\) : codexChip\('Month to date', month/, 'with no limit set the month is a plain chip, never NaN');
});

test('context view: a row says that it is being read, when it was read, or when it failed, and an older time names its day', () => {
  const vm = require('node:vm');
  const escape = html.slice(html.indexOf('const escapeHtml'), html.indexOf('\n', html.indexOf('const escapeHtml')));
  const helpers = html.slice(html.indexOf('const planClock = '), html.indexOf('// One line of the card'));
  const { rowStamp } = vm.runInNewContext(`${escape}\n${helpers}; ({ rowStamp })`, {});
  const words = (markup) => markup.replace(/<[^>]*>/g, '');
  const today = new Date(); today.setHours(0, 1, 0, 0);
  const earlier = new Date(); earlier.setDate(earlier.getDate() - 3); earlier.setHours(12, 0, 0, 0);
  const day = (date) => date.toLocaleString([], { weekday: 'short', hour: '2-digit', minute: '2-digit' });
  assert.equal(words(rowStamp({ loading: false, checkedAt: '' })), 'not read yet');
  assert.equal(rowStamp({ loading: true, checkedAt: CHECKED }), '<span class="updated plan-stamp reading">reading…</span>', 'a row being read says so, whatever it said before');
  assert.equal(words(rowStamp({ loading: false, checkedAt: CHECKED })), `read ${clock(CHECKED)}`, 'no time from the server: the time the page read finished');
  assert.equal(words(rowStamp({ loading: false, checkedAt: CHECKED }, { readAt: today.toISOString() })), `read ${clock(today.toISOString())}`, "the vendor's own read time wins, as a clock time on the same day");
  assert.equal(words(rowStamp({ loading: false, checkedAt: CHECKED }, { readAt: earlier.toISOString() })), `read ${day(earlier)}`, 'an earlier day names its weekday');
  assert.equal(words(rowStamp({ loading: false, checkedAt: CHECKED }, { failed: true })), `failed ${clock(CHECKED)}`, 'a failure carries the time of the try, not an old reading time');
  assert.equal(words(rowStamp({ loading: false, checkedAt: CHECKED }, { failed: true, readAt: today.toISOString(), lastGood: earlier.toISOString() })), `failed ${clock(CHECKED)} · last good ${day(earlier)}`);
  assert.match(rowStamp({ loading: false, checkedAt: CHECKED }, { failed: true }), /plan-stamp failed/);
  // The loaders keep the time the read finished, for a failure as for a success, clear the old error on a success and the numbers on a failure.
  const loaders = html.slice(html.indexOf('const loadPlan = '), html.indexOf('// One press re-reads everything'));
  assert.equal((loaders.match(/plan\.checkedAt = new Date\(\)\.toISOString\(\)/g) || []).length, 1);
  assert.equal((loaders.match(/codex\.checkedAt = new Date\(\)\.toISOString\(\)/g) || []).length, 1);
  assert.match(loaders, /plan\.error = '';/);
  assert.match(loaders, /codex\.error = '';/);
  assert.match(loaders, /plan\.data = null; plan\.error = error\.message;/);
  assert.match(loaders, /codex\.data = null; codex\.error = error\.message;/);
});

test('selected tabs panel: each mode states its effect in a visible line, not only in a tooltip', () => {
  const panel = html.slice(html.indexOf('const MODE_LINES = '), html.indexOf('const detail = mode === \'batch\''));
  for (const mode of ['move', 'archive', 'batch']) assert.match(panel, new RegExp(`${mode}: '[^']*closes`, 'i'), mode);
  assert.match(panel, /archive: '[^']*stops their processes/, 'the destructive effect of Archive is spelled out');
  assert.match(panel, /move: '[^']*stops their processes[^']*resumes verified agent sessions/, 'Move says processes stop and only verified agents come back');
  assert.match(html, /<p class="mp-note" id="mode-effect">\$\{escapeHtml\(MODE_LINES\[mode\]\)\}<\/p>/, 'the line is in the panel, escaped');
});

test('context view: compact mode shows each row\'s state as a badge, in the table\'s own values, and full mode is unchanged', () => {
  const escapeHtml = value => String(value).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
  const start = html.indexOf('const STATE_TIPS');
  const { contextStateBadge } = new Function('escapeHtml', `${html.slice(start, html.indexOf('// Compact rows keep the same tick box'))}; return { contextStateBadge };`)(escapeHtml);
  assert.match(contextStateBadge({ busy: 'idle' }), /^<span class="status idle" title="Waiting at its prompt\.">idle<\/span>$/);
  assert.match(contextStateBadge({ busy: 'busy' }), /^<span class="status working" title="In the middle of a turn\.">busy<\/span>$/, 'busy uses the page\'s amber working colour');
  assert.match(contextStateBadge({ busy: 'unknown' }), /^<span class="status " title="The pane&#39;s state could not be read\.">unknown<\/span>$/, 'unknown stays neutral');
  assert.match(contextStateBadge({ busy: '<b>' }), /&lt;b&gt;/, 'a value outside the three is escaped');
  // the compact row has the badge between the percent and Open, on every row, and the table still prints the plain value
  assert.match(html, /contextPercent\(row, contextLevel\(row, thresholds\)\)\}\$\{staleNote\(row\)\}\$\{contextStateBadge\(row\)\}\$\{openTabButton\(row\)\}\$\{clearMarkHtml\(row\)\}<\/label>`;/);
  assert.match(html, /<td>\$\{escapeHtml\(row\.busy\)\}\$\{clearMarkHtml\(row\)\}<\/td><td>\$\{escapeHtml\(contextAge\(row\.age_s\)\)\}<\/td>/, 'full mode prints the same plain value, with the clear mark after it');
  assert.match(html, /\.ctx-compact \.compact-tab \.status \{ flex: none;/);
});

test('context view: a chip is coloured by the percent it prints', () => {
  const start = html.indexOf('const PLAN_WARN = 70');
  const vm = require('node:vm');
  const { planLevel } = vm.runInNewContext(`${html.slice(start, html.indexOf('const planClock'))}; ({ planLevel })`, {});
  assert.equal(planLevel(69.4), '', 'reads 69%, not amber');
  assert.equal(planLevel(69.6), 'warn', 'reads 70%, amber');
  assert.equal(planLevel(84.4), 'warn');
  assert.equal(planLevel(84.6), 'bad', 'reads 85%, red');
  assert.equal(planLevel(102), 'bad');
  assert.equal(planLevel(0), '');
  assert.match(html, /const level = planLevel\(item\.percent_used\);/, 'the Claude chips use the same rule');
});

test('workspaces view: the compact toggle shows names and tick boxes only, escaped, and is remembered safely', () => {
  const view = html.slice(html.indexOf('const compactTabView'), html.indexOf('const workspaceView'));
  assert.match(view, /data-select-tab="\$\{escapeHtml\(tab\.id\)\}"/, 'compact rows keep the selection tick box');
  for (const field of ['tab.label', 'workspace.label']) assert.ok(view.includes(`escapeHtml(${field}`), field);
  // The one copy button copies the tab's own name, escaped, so a tab can be referred to quickly. No command and no folder lines.
  assert.match(view, /class="copy-name" data-command="\$\{escapeHtml\(tab\.label\)\}" data-copied="Tab name copied"/);
  assert.equal((view.match(/data-command/g) || []).length, 1, 'compact view carries no command buttons or folder lines');
  assert.equal(/Copy (move|archive|cleanup|restore)/.test(view), false);
  assert.match(html, /try \{ return localStorage\.getItem\(COMPACT_KEY\) === '1'; \} catch \{ return false; \}/);
  assert.match(html, /workspaces\.map\(state\.compact \? compactWorkspaceView : workspaceView\)/);
  // Names wrap in the compact Workspaces view so a phone shows them in full; the Context rows wrap the same way (next test).
  assert.match(html, /\.workspaces\.compact \.compact-tab \.tab-name \{[^}]*white-space: normal;[^}]*overflow-wrap: anywhere/);
  assert.doesNotMatch(html, /\.workspaces\.compact \.workspace-title strong \{[^}]*white-space: normal/, 'workspace names keep their one line');
});

test('phone layout: Context session names wrap instead of being cut, and the header stops sticking on a narrow screen', () => {
  assert.match(html, /\.ctx-compact \.compact-tab \.tab-name \{[^}]*white-space: normal;[^}]*overflow-wrap: anywhere/);
  assert.doesNotMatch(html, /\.ctx-compact \.compact-tab \.tab-name \{[^}]*text-overflow: ellipsis/, 'no ellipsis on a session name');
  assert.match(html, /@media \(max-width: 600px\) \{ \.topbar \{ position: static; \} \.controls \{ flex-wrap: wrap; \} \.search \{ flex: 1 1 100%; \} \.move-panel \.mode-row \{ margin-left: 0; \} \}/, 'the filter has its own row on a phone, and the mode buttons start at the left edge');
  assert.match(html, /@media \(max-width: 640px\) \{ \.summary \{ gap: 8px;[^}]*\} \.metric \{ min-height: 0;/, 'the three counts stay in one row on a phone');
  assert.equal(/@media \(max-width: 640px\) \{ \.summary \{ grid-template-columns: 1fr;/.test(html), false);
  assert.match(html, /\.toast \{[^}]*max-width: calc\(100vw - 48px\); overflow-wrap: anywhere/, 'a long message stays inside the screen');
});

test('context view: the handoff request command is built by the server from ticked identities, never by the page', () => {
  const view = html.slice(html.indexOf('// ---- Context view'), html.indexOf('// ---- Snapshot-backed views'));
  assert.match(view, /api\.run\('handoff-command', \{ labels, panes \}\)/);
  assert.equal(/herdr --session|send-text|send-keys/.test(view), false, 'the page never assembles the shell command');
  assert.equal(/picked\.set\(row\.label/.test(view), false, 'no session starts ticked: the only writer of a tick is the box itself');
});

test('context view: the handoff and restart command is built by the server from ticked references, and the page copies it', () => {
  const view = html.slice(html.indexOf('// ---- Context view'), html.indexOf('// ---- Snapshot-backed views'));
  assert.match(view, /api\.run\('handoff-restart-command', \{ panes: refs \}\)/);
  assert.match(view, /id="restart-copy"[^>]*>\$\{context\.restartBusy \? 'Building…' : `Copy handoff and restart command for/);
  assert.equal(/handoff-restart:|--confirm|herdr-organizer/.test(view), false, 'the page never assembles the command or its confirm string');
  assert.equal(/\bpane send-text|send-keys|agent prompt/.test(view), false, 'the page types nothing into a pane');
  assert.match(view, /restartBusy = true; renderContext\(\);/, 'the button is disabled while the command is built');
});

// Runs the page's own restart filter on plain rows, so the check is of the shipped code and not of a copy.
function restartFunctions(context = {}) {
  const start = html.indexOf('const sessionName = ');
  const end = html.indexOf('const percentLevel = ');
  const vm = require('node:vm');
  const escapeHtml = value => String(value).replace(/[&<>"']/g, ch => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[ch]);
  return vm.runInNewContext(`${html.slice(start, end)}; ({ pickKeyOf, restartReason, restartPlan, restartNote, clearMarked, clearMarkText, clearMarkHtml, staleNote, dismissKeyOf })`, { context, escapeHtml });
}

test('context view: only an ordinary idle session with a live pane can be put into the restart command, and each other ticked row says why', () => {
  const { restartReason, restartPlan, restartNote } = restartFunctions();
  const row = (extra = {}) => ({ id: 'aaaaaaaa', map: 'work', tab_label: null, kind: 'session', busy: 'idle', herdr_session: 'project-a', pane_id: 'wC1:p3', leader: null, ...extra });
  assert.equal(restartReason(row()), '');
  assert.equal(restartReason(row({ kind: 'ship' })), 'a firstmate session');
  assert.equal(restartReason(row({ kind: 'secondmate' })), 'a firstmate session');
  assert.equal(restartReason(row({ kind: 'primary' })), 'a firstmate session');
  assert.equal(restartReason(row({ leader: { label: 'leader-demo' } })), 'a firstmate session', 'a leader read from its transcript is still a firstmate session');
  assert.equal(restartReason(row({ busy: 'busy' })), 'busy');
  assert.equal(restartReason(row({ busy: 'unknown' })), 'state unknown');
  assert.equal(restartReason(row({ pane_id: null })), 'no live pane');
  const rows = [row({ id: 'aaaaaaa1', pane_id: 'wC1:p1', tab_label: 'one' }), row({ id: 'aaaaaaa2', pane_id: 'wC1:p2', tab_label: 'two', busy: 'busy' }), row({ id: 'aaaaaaa3', pane_id: 'wC1:p3', tab_label: 'three', kind: 'ship' }), row({ id: 'aaaaaaa4', pane_id: 'wC1:p4', tab_label: 'four' }), { ...row({ id: '', pane_id: 'wK:p2', kind: 'leader' }), leader: { label: 'leader-demo' } }];
  const picked = new Map([['project-a|wC1:p1|aaaaaaa1', true], ['project-a|wC1:p2|aaaaaaa2', true], ['project-a|wC1:p3|aaaaaaa3', true], ['leader-demo', true]]);
  const plan = JSON.parse(JSON.stringify(restartPlan(rows, picked)));
  assert.deepEqual(plan.refs, ['project-a|wC1:p1|aaaaaaa1'], 'only a ticked, ordinary, idle row; an unticked idle row is not added');
  assert.deepEqual(plan.excluded, [{ name: 'two', reason: 'busy' }, { name: 'three', reason: 'a firstmate session' }, { name: 'leader-demo', reason: 'a firstmate session' }]);
  assert.equal(restartNote(plan, 4), 'Not included: two (busy), three (a firstmate session), leader-demo (a firstmate session).');
  assert.equal(restartNote({ refs: [], excluded: [] }, 0), 'Ordinary idle sessions only.');
  assert.equal(restartNote({ refs: ['x'], excluded: [] }, 1), '', 'nothing to explain when every ticked row is included');
  assert.equal(restartPlan(rows, new Map()).refs.length, 0, 'nothing starts ticked');
});

test('context view: a pane that still reports its old session after a typed /clear is marked, and the mark ends on a new id, on Dismiss and after 12 hours', () => {
  const context = { dismissed: new Set() };
  const f = restartFunctions(context);
  const row = (extra = {}) => ({ id: 'aaaaaaa1', map: 'work', kind: 'session', busy: 'idle', herdr_session: 'project-a', pane_id: 'wC1:p1', leader: null, percent: 12, ...extra });
  const cleared = { cleared_at: '2026-10-26T01:25:13.000Z', cleared_run: 'handoff-20261026-010000-aaaaaa', still_old_id: true };
  // 1. Marked: the time, the plain words, a Dismiss button keyed by run, pane and id, and the restart reason names it; the percent is flagged.
  const marked = row(cleared);
  assert.equal(f.clearMarked(marked), true);
  assert.match(f.clearMarkText(marked), /^cleared \d\d:\d\d, Herdr still reports the old session$/);
  const markHtml = f.clearMarkHtml(marked);
  assert.match(markHtml, /^<span class="clear-mark">[^]*<\/span>$/);
  assert.match(markHtml, /Herdr still reports the old session/);
  assert.match(markHtml, /data-dismiss="handoff-20261026-010000-aaaaaa\|wC1:p1\|aaaaaaa1"[^>]*>Dismiss</);
  assert.match(f.restartReason(marked), /^cleared \d\d:\d\d, Herdr still reports the old session$/, 'its restart is refused with that text');
  assert.equal(f.restartPlan([marked], new Map([['project-a|wC1:p1|aaaaaaa1', true]])).refs.length, 0);
  assert.match(f.staleNote(marked), /may be stale/);
  // 2. Ends when the pane reports another id: the server sends no clear fields for that row, so it is an ordinary row again.
  const renewed = row({ id: 'bbbbbbb2' });
  assert.equal(f.clearMarked(renewed), false);
  assert.equal(f.clearMarkHtml(renewed), '');
  assert.equal(f.staleNote(renewed), '');
  assert.equal(f.restartReason(renewed), '');
  // 3. Ends on Dismiss: the restart is allowed again, and the percent keeps its note.
  context.dismissed.add(f.dismissKeyOf(marked));
  assert.equal(f.clearMarked(marked), false);
  assert.equal(f.clearMarkHtml(marked), '');
  assert.equal(f.restartReason(marked), '');
  assert.match(f.staleNote(marked), /may be stale/, 'the percent keeps its note');
  // A dismissal belongs to the run, the pane and the id: a later run on the same pane is marked again.
  assert.equal(f.clearMarked(row({ ...cleared, cleared_run: 'handoff-20261026-030000-bbbbbb' })), true);
  assert.equal(f.clearMarked(row({ ...cleared, id: 'ccccccc3' })), true);
  // 4. Ends after 12 hours: the server sends still_old_id false and the time; the restart is allowed and the percent keeps its note.
  const aged = row({ ...cleared, still_old_id: false });
  assert.equal(f.clearMarked(aged), false);
  assert.equal(f.restartReason(aged), '');
  assert.match(f.staleNote(aged), /may be stale/);
  // A row with no run id is never marked.
  assert.equal(f.clearMarked(row({ cleared_at: cleared.cleared_at, still_old_id: true })), false);
});

test('context view: Dismiss is a per-viewer note in this browser only, and never reaches the server', () => {
  const view = html.slice(html.indexOf('// ---- Context view'), html.indexOf('// ---- Snapshot-backed views'));
  const dismiss = view.slice(view.indexOf('const dismissClear = '), view.indexOf('const copyRestart = '));
  assert.match(dismiss, /localStorage\.setItem\(CLEAR_DISMISS_KEY/);
  assert.match(dismiss, /try \{ localStorage\.setItem[^]*\} catch/, 'storage is inside try/catch');
  assert.equal(/api\.run|fetch\(|navigator\.clipboard/.test(dismiss), false, 'a dismissal is never sent anywhere');
  assert.match(html, /function readDismissedClears\(\) \{\s*try \{/, 'the read is inside try/catch too');
});

// Runs the page's own pick-key and prune functions on plain rows, so the check is of the shipped code and not of a copy.
function pickFunctions() {
  const start = html.indexOf('const pickKeyOf = ');
  const end = html.indexOf('const percentLevel = ');
  const vm = require('node:vm');
  return vm.runInNewContext(`${html.slice(start, end)}; ({ pickKeyOf, prunePicks })`, {});
}

test('context view: a tick is keyed by session, pane and session id, and a reload drops ticks whose session changed', () => {
  const { pickKeyOf, prunePicks } = pickFunctions();
  const row = (id, pane) => ({ id, herdr_session: 'project-a', pane_id: pane, leader: null });
  assert.equal(pickKeyOf(row('aaaaaaaa', 'wC1:p3')), 'project-a|wC1:p3|aaaaaaaa');
  assert.equal(pickKeyOf({ ...row('', 'wC1:p3') }), '', 'a pane with no session id is not pickable');
  assert.equal(pickKeyOf({ ...row('bbbbbbbb', 'wK:p2'), leader: { label: 'leader-demo' } }), 'leader-demo', 'a leader keeps its label key');
  // Session X is ticked in wC1:p3; the next load shows session Y in the same pane, and X is gone.
  const picked = new Map([['project-a|wC1:p3|aaaaaaaa', true], ['project-a|wC1:p4|cccccccc', true], ['leader-demo', true]]);
  prunePicks(picked, [row('dddddddd', 'wC1:p3'), row('cccccccc', 'wC1:p4'), { ...row('', 'wK:p2'), leader: { label: 'leader-demo' } }]);
  assert.deepEqual([...picked.keys()].sort(), ['leader-demo', 'project-a|wC1:p4|cccccccc'], 'the pane that now runs another session is not ticked');
  assert.equal(picked.get(pickKeyOf(row('dddddddd', 'wC1:p3'))), undefined, 'the new session in the reused pane starts unticked');
});

// Runs the page's own destination rules on plain data, so the check is of the shipped code and not of a copy.
function destinationFunctions() {
  const start = html.indexOf('const LEADER_WORKSPACE_LABEL = ');
  const end = html.indexOf('const archiveTabKey = ');
  const vm = require('node:vm');
  return vm.runInNewContext(`${html.slice(start, end)}; ({ isLeaderTabLabel, restoreDestinations, ownWorkspace, defaultDestination, chosenOrDefaultDestination })`, {});
}

test('restore destinations: leader-space is offered only for leader tabs, and the default is the workspace with the archive\'s own name', () => {
  const { isLeaderTabLabel, restoreDestinations, ownWorkspace, defaultDestination, chosenOrDefaultDestination } = destinationFunctions();
  // leader-space is first in the list, as it is on the operator's machine.
  const workspaces = [{ id: 'wBK', label: 'leader-space' }, { id: 'wA8', label: 'demo' }, { id: 'wB1', label: 'ops' }];
  const tab = label => ({ label });
  assert.deepEqual(['big-boss', 'leader-demo', 'leader-x'].map(isLeaderTabLabel), [true, true, true]);
  assert.deepEqual(['leader-', 'demo', '', undefined, 'my-leader-tab'].map(isLeaderTabLabel), [false, false, false, false, false]);
  assert.deepEqual(restoreDestinations(workspaces, [tab('shell'), tab('claude')]).map(item => item.id), ['wA8', 'wB1'], 'ordinary tabs never see leader-space');
  assert.deepEqual(restoreDestinations(workspaces, [tab('leader-demo'), tab('big-boss')]).map(item => item.id), ['wBK'], 'leader tabs see only leader-space');
  assert.equal(restoreDestinations(workspaces, [tab('leader-demo'), tab('shell')]).length, 0, 'a mix has no destination');
  // The first open workspace is leader-space, yet an ordinary selection defaults to the workspace named like its archive.
  const offered = restoreDestinations(workspaces, [tab('shell')]);
  assert.equal(defaultDestination(offered, ['ops (selected tabs)']), 'wB1');
  assert.equal(defaultDestination(offered, ['no such workspace']), 'wA8', 'without a match, the first offered one, never leader-space');
  assert.equal(defaultDestination([], ['demo']), '');
  assert.equal(ownWorkspace(offered, ['ops (selected tabs) (selected tabs)']), 'wB1');
  assert.equal(ownWorkspace(offered, ['no such workspace']), '', 'no name match is not a guess');
  const chosen = {};
  assert.equal(chosenOrDefaultDestination(chosen, 'k', offered, ['demo']), 'wA8');
  assert.deepEqual(chosen, {}, 'a default is never stored, so it cannot carry into the next selection');
  assert.equal(chosenOrDefaultDestination(chosen, 'k', offered, ['ops']), 'wB1', 'the next selection gets its own default');
  chosen.k = 'wB1';
  assert.equal(chosenOrDefaultDestination(chosen, 'k', offered, ['demo']), 'wB1', 'a destination the user picked stays while it is offered');
  chosen.k = 'wBK';
  assert.equal(chosenOrDefaultDestination(chosen, 'k', offered, ['demo']), 'wA8', 'a stale choice of leader-space is replaced');
});

test('restore destinations: every restore panel and per-tab button follows the leader convention', () => {
  assert.match(html, /restoreDestinations\(data\.workspaces \|\| \[\], selected\.map/, 'the single-archive panel');
  assert.match(html, /restoreDestinations\(groupDestinations\(batch, data\), pickedTabs\)/, 'the group panel');
  assert.match(html, /groupDestinations\(batch, state\.data\)\.filter\(workspace => workspace\.label !== LEADER_WORKSPACE_LABEL\)/, 'the group picker offers no leader-space');
  assert.match(html, /const target = leader \? groupLeaderDestination\(batchId\) : \(destination \|\| memberOwnDestination\(member, batchId\)\);/, 'a leader tab targets leader-space on its own, another tab its own workspace unless the picker says otherwise');
  assert.equal(/groupTabDestination\(batch, [A-Za-z]*\)[^;]*\[0\]/.test(html), false, 'no destination falls back to the first workspace of the list');
  assert.equal(html.includes('keepOrDefaultDestination'), false, 'only the change handlers store a destination');
});

test('context view: the compact toggle keeps the tick box, puts the percent next to the name, and is remembered safely', () => {
  const view = html.slice(html.indexOf('const contextCompactRow'), html.indexOf('const contextRow = '));
  assert.match(view, /handoffPickBox\(row\)/, 'compact rows keep the handoff tick box');
  assert.ok(view.indexOf('escapeHtml(sessionName(row))') < view.indexOf('contextPercent(row'), 'the percent follows the session name');
  assert.match(html, /try \{ return localStorage\.getItem\(CONTEXT_COMPACT_KEY\) === '1'; \} catch \{ return false; \}/);
  assert.match(html, /context\.compact \? `<div class="ctx-compact">/);
});

test('context table: every session row has an Open button that sends only a session name, pane id and the row\'s 8-character session id', () => {
  assert.match(html, /const openTabButton = row => row\.pane_id && row\.herdr_session && row\.id/);
  assert.match(html, /\$\{openTabButton\(row\)\}<\/td><\/tr>/, 'the table row carries it');
  assert.match(html, /\$\{contextPercent\(row, contextLevel\(row, thresholds\)\)\}\$\{staleNote\(row\)\}\$\{contextStateBadge\(row\)\}\$\{openTabButton\(row\)\}\$\{clearMarkHtml\(row\)\}<\/label>/, 'and so does the compact row');
  const handler = html.slice(html.indexOf('const openTab = async'), html.indexOf('const copyHandoff'));
  assert.match(handler, /api\.run\('focus-tab', \{ session: button\.dataset\.session, pane_id: button\.dataset\.pane, id: button\.dataset\.id \}\)/);
  assert.equal(/tab_id|command|args/.test(handler), false, 'the page names no tab and builds no command');
});

// Behavioural check of the manual identity save: a save outlives its form, so Close form or Cancel can be pressed
// while the request runs. The page's own save and open functions run with stand-ins for the server and the view.
function loadManualSave() {
  const vm = require('vm');
  const slice = (from, to) => html.slice(html.indexOf(from), html.indexOf(to));
  const code = [
    slice('let manualAttempt = 0;', 'const buildShare = '),
    slice('const openArchiveManual = ', 'const applyFromArchiveAll = '),
  ].join('\n');
  const pending = [];
  const context = {
    restart: { manual: {} },
    toasts: [],
    renders: 0,
    pending,
    api: { run: (action, params) => new Promise((resolve, reject) => pending.push({ action, params, resolve, reject })) },
    showToast: (message) => context.toasts.push(message),
    rerenderManual: () => { context.renders += 1; },
    renderRestart: () => {},
    renderArchiveAll: () => {},
    manualKey: (session, paneId) => `${session}|${paneId}`,
    document: { querySelector: () => null },
    CSS: { escape: (value) => value },
    String,
    Boolean,
    Object,
  };
  vm.createContext(context);
  vm.runInContext(`${code}\nthis.save = saveManualIdentity; this.openManual = openManual; this.openArchiveManual = openArchiveManual;`, context);
  return context;
}

const MANUAL_KEY = 'project-a|w1:p2';
const refusal = (message, code) => Object.assign(new Error(message), { code });
const settle = () => new Promise((resolve) => setImmediate(resolve));

test('manual save: a form closed while its save runs is not left on "Saving…" when the save fails', async () => {
  const page = loadManualSave();
  page.openManual('project-a', 'w1:p2', 'claude', false);
  page.restart.manual[MANUAL_KEY].draft = '0f1e2d3c-4b5a-4968-8777-665544332211';
  const saving = page.save(MANUAL_KEY);
  assert.equal(page.restart.manual[MANUAL_KEY].saving, true);
  page.openManual('project-a', 'w1:p2', 'claude', false); // Close form, while the request is still out
  assert.equal(page.restart.manual[MANUAL_KEY].open, false);
  page.pending[0].reject(refusal('That session is already registered to another pane.', 'already_registered'));
  await saving;
  const entry = page.restart.manual[MANUAL_KEY];
  assert.equal(entry.saving, false, 'nothing is in flight any more');
  assert.equal(entry.error, 'That session is already registered to another pane.');
  assert.match(page.toasts.join('|'), /Could not save the identity for w1:p2: That session is already registered/, 'the form was closed, so the failure is told in a toast');
  // Opening the form again shows a working form with the error, not a disabled button.
  page.openManual('project-a', 'w1:p2', 'claude', false);
  assert.equal(page.restart.manual[MANUAL_KEY].open, true);
  assert.equal(page.restart.manual[MANUAL_KEY].saving, false);
  assert.equal(page.restart.manual[MANUAL_KEY].draft, '0f1e2d3c-4b5a-4968-8777-665544332211', 'the typed id is kept');
});

test('manual save: the same holds when the form is closed and reopened from the Archive all card', async () => {
  const page = loadManualSave();
  page.openArchiveManual('project-a', 'w1:p2', 'claude');
  page.restart.manual[MANUAL_KEY].draft = '0f1e2d3c-4b5a-4968-8777-665544332211';
  const saving = page.save(MANUAL_KEY);
  page.openArchiveManual('project-a', 'w1:p2', 'claude'); // close
  page.pending[0].reject(refusal('Another change is still running. Wait for it to finish.', 'busy'));
  await saving;
  page.openArchiveManual('project-a', 'w1:p2', 'claude'); // open again
  assert.deepEqual({ open: page.restart.manual[MANUAL_KEY].open, saving: page.restart.manual[MANUAL_KEY].saving }, { open: true, saving: false });
});

test('manual save: a save that succeeds after its form was cancelled still shows as saved', async () => {
  const page = loadManualSave();
  page.openManual('project-a', 'w1:p2', 'claude', false);
  page.restart.manual[MANUAL_KEY].draft = '0f1e2d3c-4b5a-4968-8777-665544332211';
  const saving = page.save(MANUAL_KEY);
  delete page.restart.manual[MANUAL_KEY]; // Cancel
  page.pending[0].resolve({ masked_id: '0f1e...2211' });
  await saving;
  assert.deepEqual({ ...page.restart.manual[MANUAL_KEY] }, { saved: '0f1e...2211' });
  assert.match(page.toasts.join('|'), /Identity saved for w1:p2/);
});

test('manual save: a late failure of a cancelled save does not touch the form opened after it', async () => {
  const page = loadManualSave();
  page.openManual('project-a', 'w1:p2', 'claude', false);
  page.restart.manual[MANUAL_KEY].draft = '0f1e2d3c-4b5a-4968-8777-665544332211';
  const first = page.save(MANUAL_KEY);
  delete page.restart.manual[MANUAL_KEY]; // Cancel
  page.openManual('project-a', 'w1:p2', 'claude', false); // a fresh form
  page.restart.manual[MANUAL_KEY].draft = 'typing';
  page.pending[0].reject(refusal('The registry refused the identity.', 'register_failed'));
  await first;
  await settle();
  assert.deepEqual({ ...page.restart.manual[MANUAL_KEY] }, { open: true, client: 'claude', draft: 'typing' }, 'the new form has no error, no saving flag and no override prompt from the old save');
});

test('manual save: a failed save keeps the form open with its error and the override prompt', async () => {
  const page = loadManualSave();
  page.openManual('project-a', 'w1:p2', 'claude', false);
  page.restart.manual[MANUAL_KEY].draft = '0f1e2d3c-4b5a-4968-8777-665544332211';
  const saving = page.save(MANUAL_KEY);
  page.pending[0].reject(refusal('That session was recorded in a different folder than this pane.', 'folder_differs'));
  await saving;
  const entry = page.restart.manual[MANUAL_KEY];
  assert.deepEqual({ open: entry.open, saving: entry.saving, needsOverride: entry.needsOverride }, { open: true, saving: false, needsOverride: 'folder_differs' });
  assert.deepEqual(page.toasts, [], 'a visible form shows its own error, so no toast');
  // A second click while a save runs is ignored.
  entry.override = true;
  const again = page.save(MANUAL_KEY);
  page.save(MANUAL_KEY);
  assert.equal(page.pending.length, 2, 'one request per click on an idle form');
  page.pending[1].resolve({ masked_id: '0f1e...2211' });
  await again;
});

// ---- The Archive group tab copies commands that run in a plain shell, with nothing sourced ----

// Renders the whole Archive group tab (batchesView) and its selected-tabs box (groupPanelView) from the page's own source.
function groupTabRender({ data, selected = [] }) {
  const line = name => html.split('\n').find(row => row.trim().startsWith('const ' + name + ' = ')).trim();
  const escapeHtml = value => String(value).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
  const plural = (count, one, many) => `${count} ${count === 1 ? one : (many || `${one}s`)}`;
  const source = [
    toolBlock(),
    ...['SESSION_NAME_PATTERN', 'TAB_ID_PATTERN', 'WORKSPACE_ID_PATTERN', 'archiveTabKey', 'percentLevel', 'tidyLabel', 'matches'].map(line),
    html.slice(html.indexOf('const LEADER_WORKSPACE_LABEL = '), html.indexOf('const archiveTabKey = ')),
    html.slice(html.indexOf('const groupPanelView'), html.indexOf('const archivedTabView')),
    html.slice(html.indexOf('const BATCH_ID_PATTERN'), html.indexOf("document.querySelector('#batches').addEventListener")),
    'return { batchesView, groupPanelView };',
  ].join('\n');
  const state = { query: '', groupTabDestinations: {}, groupPanelDestinations: {}, selectedGroupBatch: data.batches[0]?.batch_id, selectedGroupTabs: new Set(selected), selectedArchivedTabs: new Set(), data };
  const context = { data: null };
  const archiveContext = { rows: new Map() };
  const searchText = value => String(value).toLowerCase();
  const view = new Function('escapeHtml', 'plural', 'state', 'context', 'archiveContext', 'searchText', source)(escapeHtml, plural, state, context, archiveContext, searchText);
  const unescape = value => value.replace(/&quot;/g, '"').replace(/&#39;/g, "'").replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&amp;/g, '&');
  const commands = html => [...html.matchAll(/<button[^>]*data-command="([^"]*)"[^>]*>([^<]*)<\/button>/g)].map(match => ({ label: match[2], command: unescape(match[1]) }));
  return { view, state, commands, batches: view.batchesView(data), panel: view.groupPanelView(data) };
}

function groupFixture(organizerCommand) {
  const archiveA = '20261014-101500-demo';
  const archiveB = '20261014-101600-ops';
  const batchId = 'batch-20261014-101500';
  const tab = (id, label) => ({ id, label, pane_count: 1, resumable_agent_count: 1, unresumable_agent_count: 0 });
  const batch = {
    batch_id: batchId, herdr_session: 'demo', member_count: 2, counts: { archived: 2 },
    duplicate_tabs: [{ label: 'shell', archive_id: archiveB }],
    members: [
      { archive_id: archiveA, workspace_id: 'wA', workspace_label: 'demo', status: 'archived', snapshot: true, tabs: [tab('w9J:t2', 'shell'), tab('w9J:t3', 'claude')] },
      { archive_id: archiveB, workspace_id: 'wB', workspace_label: 'ops', status: 'archived', tabs: [tab('w8K:t2', 'shell')] },
    ],
  };
  const data = { herdr_session: 'demo', boot_time: '2026-10-14T01:00:00.000Z', archives: [{ archive_id: archiveA, created_at: '2026-10-13T10:00:00.000Z' }], workspaces: [{ id: 'wE1', label: 'demo' }, { id: 'wO1', label: 'ops' }], batches: [batch], ...(organizerCommand === undefined ? {} : { organizer_command: organizerCommand }) };
  return { data, archiveA, archiveB, batchId };
}

test('the group line names the servers a snapshot saw running, and the snapshot restore button says it starts them', () => {
  const { data, batchId } = groupFixture(ORGANIZER);
  const withServers = structuredClone(data);
  withServers.batches[0].servers = { reader: { port: 8768 }, organizer: { port: 8767 } };
  const { batches } = groupTabRender({ data: withServers });
  assert.match(batches, /Snapshot: 1 workspace · 2 tabs · 2 resumable agents · restore also starts, if not running: reader server \(port 8768\), organizer server \(port 8767\)/);
  assert.match(batches, /It also starts the servers the snapshot saw running \(listed on the line above the buttons\), each only if it is not running\./, 'the button says so');
  assert.equal(groupTabRender({ data }).batches.includes('restore also starts'), false, 'a snapshot with no recorded server says nothing');
  assert.equal(groupTabRender({ data }).batches.includes('It also starts the servers'), false);
  const withStore = structuredClone(data);
  withStore.batches[0].servers = { reader: { port: 8768 }, store: {} };
  assert.match(groupTabRender({ data: withStore }).batches, /restore also starts, if not running: reader server \(port 8768\), store service</, 'the store service is named with no port');
  const storeOnly = structuredClone(data);
  storeOnly.batches[0].servers = { store: { folder: '/private/place' } };
  const storeOnlyHtml = groupTabRender({ data: storeOnly }).batches;
  assert.match(storeOnlyHtml, /restore also starts, if not running: store service</);
  assert.equal(storeOnlyHtml.includes('/private/place'), false, 'a folder that reaches the page is not shown');
  const odd = structuredClone(data);
  odd.batches[0].servers = { reader: { port: '8768<img>' }, organizer: { port: 0 }, evil: { port: 4 } };
  assert.equal(groupTabRender({ data: odd }).batches.includes('restore also starts'), false, 'only a whole port number of a known server is shown');
  const one = structuredClone(data);
  one.batches[0].servers = { organizer: { port: 8767 } };
  assert.match(groupTabRender({ data: one }).batches, /restore also starts, if not running: organizer server \(port 8767\)</);
  const command = groupTabRender({ data: withServers }).commands(groupTabRender({ data: withServers }).batches).find(item => item.label === 'Copy restore snapshot + resume agents');
  assert.equal(command.command, `${ORGANIZER} --session demo restore-batch --batch ${batchId} --snapshot-only --resume-agents --execute --confirm ${batchId}`, 'the command is the same one: the servers need no other');
});

test('the Archive group tab copies commands that start the tool by path, so nothing has to be sourced', () => {
  const { data, archiveA, archiveB, batchId } = groupFixture(ORGANIZER);
  const picked = [`${archiveA}::w9J:t2`, `${archiveA}::w9J:t3`, `${archiveB}::w8K:t2`];
  const { batches, panel, commands } = groupTabRender({ data, selected: picked });
  const all = [...commands(batches), ...commands(panel)];
  const byLabel = label => all.filter(item => item.label === label).map(item => item.command);
  // Every argument, --execute and --confirm guard and preview form is the one the tab always had, behind the new start.
  assert.deepEqual(byLabel('Copy restore snapshot + resume agents'), [`${ORGANIZER} --session demo restore-batch --batch ${batchId} --snapshot-only --resume-agents --execute --confirm ${batchId}`]);
  assert.deepEqual(byLabel('Copy restore all + resume agents'), [`${ORGANIZER} --session demo restore-batch --batch ${batchId} --resume-agents --execute --confirm ${batchId}`]);
  assert.deepEqual(byLabel('Copy restore all (layout only)'), [`${ORGANIZER} --session demo restore-batch --batch ${batchId} --execute --confirm ${batchId}`]);
  assert.deepEqual(byLabel('Copy remove 1 duplicate tab'), [`${ORGANIZER} --session demo dedupe-group --batch ${batchId} --execute --confirm ${batchId}`]);
  assert.deepEqual(byLabel('Copy delete group + 2 archives'), [`${ORGANIZER} delete-batch --batch ${batchId} --archives --execute --confirm delete-archives:${batchId}`], 'delete-batch never took a session');
  assert.deepEqual(byLabel('Copy delete group record only'), [`${ORGANIZER} delete-batch --batch ${batchId} --execute --confirm ${batchId}`]);
  assert.deepEqual(byLabel('Copy restore + resume agents'), [
    `${ORGANIZER} --session demo restore --archive ${archiveA} --resume-agents --execute --confirm ${archiveA}`,
    `${ORGANIZER} --session demo restore --archive ${archiveB} --resume-agents --execute --confirm ${archiveB}`,
  ], 'one per archived workspace');
  assert.deepEqual(byLabel('Copy resume tab'), [
    `${ORGANIZER} --session demo restore-tab --archive ${archiveA} --tab w9J:t2 --to-workspace wE1 --execute --confirm ${archiveA}`,
    `${ORGANIZER} --session demo restore-tab --archive ${archiveA} --tab w9J:t3 --to-workspace wE1 --execute --confirm ${archiveA}`,
    `${ORGANIZER} --session demo restore-tab --archive ${archiveB} --tab w8K:t2 --to-workspace wO1 --execute --confirm ${archiveB}`,
  ], 'one per tab, into the open workspace named like its archive');
  const box = commands(panel).filter(item => item.label === 'Copy restore + resume');
  assert.equal(box.length, 1, 'the Restore selected group tabs box has its one button');
  assert.deepEqual(box[0].command.split(' && '), [
    `${ORGANIZER} --session demo restore-tabs --archive ${archiveA} --tab w9J:t2 --tab w9J:t3 --to-workspace wE1 --execute --confirm ${archiveA}`,
    `${ORGANIZER} --session demo restore-tabs --archive ${archiveB} --tab w8K:t2 --to-workspace wE1 --execute --confirm ${archiveB}`,
  ], 'one restore per archive, each started the same way');
  assert.ok(all.length >= 10, 'the tab offered every kind of copy button');
  for (const item of all.filter(entry => entry.command)) {
    assert.equal(/(^|[\s&;|])herdr-organizer(\s|$)/.test(item.command), false, `${item.label} does not need the sourced function`);
    assert.ok(item.command.startsWith(`${ORGANIZER} `), `${item.label} starts the tool by path`);
  }
});

test('the Archive group tab never names the sourced herdr-organizer function in a command', () => {
  const section = html.slice(html.indexOf('// ---- Archive group (its own tab) ----'), html.indexOf('// ---- Context rollover'));
  const panel = html.slice(html.indexOf('const groupPanelView'), html.indexOf('const archivedTabView'));
  assert.equal(section.includes('herdr-organizer'), false);
  assert.equal(panel.includes('herdr-organizer'), false);
});

test('a command is built only from the exact command the server sends: python3 and one shell word', () => {
  const quoted = "python3 '/Users/o'\\''brien/my tools/workspace-organizer.py'";
  for (const good of [ORGANIZER, quoted, 'python3 workspace-organizer.py']) {
    const { batches } = groupTabRender({ data: groupFixture(good).data });
    assert.ok(batches.includes(`data-command="${good.replace(/'/g, '&#39;')} --session demo restore-batch`), good);
  }
  const bad = ['', undefined, null, 5, 'herdr-organizer', 'python3', 'python3 ', 'python3 /a/b.py; rm -rf x', 'python3 /a/b.py && echo', 'python3 /a/b.py\nrm x', "python3 '/a/b.py' x", "python3 '/a/b.py", 'python3 $(id)', 'python3 `id`', "bash /a/b.py", "python3 '/a/\u0007b.py'", " python3 /a/b.py"];
  for (const value of bad) {
    const { data } = groupFixture(value === undefined ? undefined : value);
    if (value === null || value === 5) data.organizer_command = value;
    const { batches, panel, commands } = groupTabRender({ data, selected: [`20261014-101500-demo::w9J:t2`] });
    assert.deepEqual(commands(batches).concat(commands(panel)).filter(item => item.command), [], `no command for ${JSON.stringify(value)}`);
  }
});

test('without the server\'s command the Archive group tab says why and every button is empty', () => {
  const { data } = groupFixture(undefined);
  const { batches, panel } = groupTabRender({ data, selected: ['20261014-101500-demo::w9J:t2'] });
  assert.match(batches, /The organizer server did not say where its tool is/);
  assert.match(batches, /organizer-serve\.sh --restart/);
  assert.match(panel, /The organizer server did not say where its tool is/);
  assert.equal(/data-command="[^"]/.test(batches + panel), false, 'no button carries a command');
  // No group yet: nothing to copy, so no note either.
  assert.equal(groupTabRender({ data: { ...data, batches: [] } }).batches.includes('did not say'), false);
});
