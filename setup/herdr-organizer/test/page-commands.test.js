'use strict';

// Every command the organizer page copies runs in a plain shell with nothing sourced: it starts the tool by path
// (`python3 <absolute path of workspace-organizer.py>`), never with `herdr-organizer`, a zsh function that has to be sourced first.
// These tests run the page's whole script in a stand-in browser (page-harness.js) and read what it draws, so they cover every tab,
// the selected-tabs panels and the previews the server builds. The server's own command builders are tested in api.test.js.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { bootPage, html } = require('./page-harness');
const { startServer, client, FIXTURE_TOOL } = require('./helpers');

// The old way of starting the tool, as a command word: at the start of a command, or after a space, `;`, `&`, `|` or `(`.
const SOURCED = /(?:^|[\s;&|(])herdr-organizer(?:\s|$)/;
const TOOL = FIXTURE_TOOL;
const SESSION = 'project-a';

const tab = (id, label, index) => ({ id, label, index, pane_count: 1, agent_statuses: {}, agent_resume: [], working_folders: [], agent_sessions: [], resumable_agent_count: 0, unresumable_agent_count: 0 });
const ARCHIVE_A = '20261014-101500-demo';
const ARCHIVE_B = '20261014-101600-ops';
const BATCH = 'batch-20261014-101500';
const BUNDLE = 'recovery-20261014T101500Z-0123456789';

function snapshot(extra = {}) {
  return {
    herdr_session: SESSION,
    boot_time: '2026-10-14T01:00:00.000Z',
    workspaces: [
      { id: 'w1', label: 'demo', tab_count: 2, pane_count: 2, tabs: [tab('w1:t1', 'shell', 1), tab('w1:t2', 'claude', 2)] },
      { id: 'w2', label: 'ops', tab_count: 1, pane_count: 1, tabs: [tab('w2:t1', 'shell', 1)] },
    ],
    archives: [
      { archive_id: ARCHIVE_A, workspace_label: 'demo', status: 'archived', tab_count: 2, pane_count: 2, resumable_pane_count: 1, shell_only_pane_count: 1, tabs: [tab('w9J:t2', 'shell', 1), tab('w9J:t3', 'claude', 2)] },
      { archive_id: ARCHIVE_B, workspace_label: 'ops', status: 'archived', tab_count: 1, pane_count: 1, resumable_pane_count: 1, shell_only_pane_count: 0, tabs: [tab('w8K:t2', 'shell', 1)] },
    ],
    batches: [{
      batch_id: BATCH, herdr_session: SESSION, status: 'completed', member_count: 2, counts: { archived: 2 }, duplicate_tabs: [{ label: 'shell', archive_id: ARCHIVE_B }],
      members: [
        { archive_id: ARCHIVE_A, workspace_id: 'wA', workspace_label: 'demo', status: 'archived', snapshot: true, tabs: [tab('w9J:t2', 'shell', 1), tab('w9J:t3', 'claude', 2)] },
        { archive_id: ARCHIVE_B, workspace_id: 'wB', workspace_label: 'ops', status: 'archived', tabs: [tab('w8K:t2', 'shell', 1)] },
      ],
    }],
    ...extra,
  };
}

// What the reconcile preview of the server looks like, with the commands built the way the server builds them.
function reconcilePreview(tool) {
  const base = `${tool} reconcile-all --bundle ${BUNDLE}`;
  return {
    bundle_id: BUNDLE,
    generated_at: '2026-10-14T10:20:00.000Z',
    sessions: [{ session: SESSION, adopt: 1, rebuild: 1, ambiguous: 1, other: 0 }],
    totals: { adopt: 1, rebuild: 1, ambiguous: 1, other: 0 },
    commands: {
      confirm: `${base} --confirm ${BUNDLE}`,
      confirm_resume: `${base} --confirm ${BUNDLE} --resume-agents`,
      confirm_extra_copy: `${base} --confirm ${BUNDLE} --copy-ambiguous --confirm-extra copy:${BUNDLE}`,
      rollback_preview: `${tool} rollback-reconcile --bundle ${BUNDLE}`,
      rollback: `${tool} rollback-reconcile --bundle ${BUNDLE} --confirm ${BUNDLE}`,
    },
  };
}

const bundles = { bundles: [{ bundle_id: BUNDLE, created_at: '2026-10-14T10:15:00.000Z', ready: true, compatible: true, problem: '', sessions: [{ name: SESSION, running: true }], before_boot: false, journal_status: '' }] };

// Drives every tab of the page, every selection panel and every preview, and returns every command the page offered on the way.
async function sweep(routes) {
  const view = await bootPage({ routes });
  const { page } = view;
  const offered = new Set();
  const collect = () => view.drawn().forEach((command) => offered.add(command));
  view.show('workspaces'); collect();
  // The selected-tabs panel in each of its three modes.
  page.state.selectedTabs = new Set(['w1:t1', 'w1:t2']);
  page.state.destinationWorkspace = 'w2';
  view.show('workspaces'); collect();
  page.state.selectedTabsAction = 'archive'; page.state.selectedTabsArchive = ARCHIVE_A; view.show('workspaces'); collect();
  page.state.selectedTabsAction = 'batch'; page.state.selectedTabsBatch = BATCH; view.show('workspaces'); collect();
  page.state.selectedTabsBatch = ''; page.state.selectedTabsAction = 'batch'; view.show('workspaces'); collect();
  page.state.selectedTabs = new Set();
  // The previews the server builds, read through the page's own API client.
  await page.runCleanupPreview(); collect();
  await page.runArchiveAllPreview(); collect();
  // The Archives tab, with a selection that opens its restore panel.
  page.state.selectedArchivedTabs = new Set([`${ARCHIVE_A}::w9J:t2`, `${ARCHIVE_A}::w9J:t3`]);
  view.show('archives'); collect();
  page.state.selectedArchivedTabs = new Set();
  // The Archive group tab, with a selection that opens its restore panel.
  page.state.selectedGroupBatch = BATCH;
  page.state.selectedGroupTabs = new Set([`${ARCHIVE_A}::w9J:t2`, `${ARCHIVE_B}::w8K:t2`]);
  view.show('group'); collect();
  // The Restart tab after a restart: the reconcile preview with its confirm, rollback and extra-copy commands.
  await page.loadBundles();
  await page.previewReconcile();
  view.show('restart'); collect();
  return { view, offered: [...offered] };
}

// The tool subcommands each command invokes (the word after the tool call and its optional --session).
const subcommands = (commands) => new Set(commands.flatMap((command) => [...command.matchAll(/workspace-organizer\.py(?: --session \S+)? ([a-z][a-z-]*)/g)].map((match) => match[1])));

test('every command the page copies starts the tool by path, on every tab, and none needs a sourced function', async () => {
  const server = await startServer();
  try {
    const { post } = await client(server);
    const routes = {
      'snapshot-data': snapshot({ organizer_command: TOOL }),
      sessions: [],
      bundles,
      // The server's own previews, built by the real adapter on the fixture runner.
      'cleanup-preview': async (params) => (await post('cleanup-preview', params)).json.data,
      'archive-all-preview': async (params) => (await post('archive-all-preview', params)).json.data,
      'reconcile-preview': reconcilePreview(TOOL),
    };
    const { offered } = await sweep(routes);
    assert.ok(offered.length >= 45, `the sweep reached most of the page (${offered.length} commands)`);
    for (const command of offered) {
      assert.equal(SOURCED.test(command), false, `no sourced function: ${command}`);
      assert.equal(/--force|--allow-active|--allow-unresumable-agents/.test(command), false, `no override flag: ${command}`);
      if (!/workspace-organizer\.py|reorder-tab|restore|archive|cleanup|reconcile|rollback|delete|move-tabs|dedupe/.test(command)) continue;
      assert.ok(command.includes(`${TOOL} `), `starts the tool by path: ${command}`);
      // Every call of the tool in the command is that exact start: no other python3 or script path is mixed in.
      assert.equal(command.split(`${TOOL} `).join('').includes('workspace-organizer.py'), false, command);
    }
    // Every command the work asked for is among them.
    assert.deepEqual([...subcommands(offered)].sort(), [
      'add-tabs-to-batch', 'archive', 'archive-all', 'archive-tabs', 'cleanup-empty-tabs', 'dedupe-group', 'delete-archive', 'delete-archived-tab', 'delete-batch',
      'move-tabs', 'reconcile-all', 'reorder-tab', 'restore', 'restore-batch', 'restore-tab', 'restore-tabs', 'rollback-reconcile',
    ]);
    // The arguments, --execute and --confirm guards are the ones each button always had.
    const has = (text) => assert.ok(offered.includes(`${TOOL} ${text}`), `offered: ${text}`);
    has('reorder-tab --tab w1:t1 --index 1 --execute');
    has('cleanup-empty-tabs --workspace w1');
    has('archive --workspace w1');
    has('archive --workspace w1 --execute --confirm w1');
    has('move-tabs --tab w1:t1 --tab w1:t2 --to-workspace w2 --execute --confirm w2');
    has(`archive-tabs --tab w1:t1 --tab w1:t2 --into-archive ${ARCHIVE_A} --execute --confirm ${ARCHIVE_A}`);
    has(`--session ${SESSION} add-tabs-to-batch --batch ${BATCH} --tab w1:t1 --tab w1:t2 --execute --confirm ${BATCH}`);
    has(`restore --archive ${ARCHIVE_A}`);
    has(`restore --archive ${ARCHIVE_A} --resume-agents --execute --confirm ${ARCHIVE_A}`);
    has(`delete-archive --archive ${ARCHIVE_A} --execute --confirm ${ARCHIVE_A}`);
    has(`delete-archived-tab --archive ${ARCHIVE_A} --tab w9J:t2 --execute --confirm ${ARCHIVE_A}:w9J:t2`);
    has(`--session ${SESSION} archive-all`);
    has(`--session ${SESSION} archive-all --snapshot --execute --confirm ${SESSION}`);
    has(`reconcile-all --bundle ${BUNDLE} --confirm ${BUNDLE} --resume-agents`);
    has(`rollback-reconcile --bundle ${BUNDLE} --confirm ${BUNDLE}`);
    has(`--session ${SESSION} restore-batch --batch ${BATCH} --resume-agents --execute --confirm ${BATCH}`);
    has(`delete-batch --batch ${BATCH} --execute --confirm ${BATCH}`);
  } finally { await server.close(); }
});

test('the restore-tabs boxes on the Archives and Archive group tabs start the tool by path too', async () => {
  const { offered } = await sweep({ 'snapshot-data': snapshot({ organizer_command: TOOL }), sessions: [], bundles, 'reconcile-preview': reconcilePreview(TOOL), 'cleanup-preview': { session: SESSION, commands: {}, workspaces: [], totals: {} } });
  assert.ok(offered.includes(`${TOOL} restore-tabs --archive ${ARCHIVE_A} --tab w9J:t2 --tab w9J:t3 --to-workspace w1 --execute --confirm ${ARCHIVE_A}`), 'Archives tab box');
  assert.ok(offered.some((command) => command.startsWith(`${TOOL} --session ${SESSION} restore-tabs --archive ${ARCHIVE_A} --tab w9J:t2 `)), 'Archive group box');
});

test('without the server\'s command no tab offers a command, and each says why', async () => {
  const view = await bootPage({ routes: { 'snapshot-data': snapshot(), sessions: [], bundles } });
  const { page } = view;
  const toolWords = /(?:reorder-tab|cleanup-empty-tabs|archive|restore|delete|move-tabs|dedupe|add-tabs-to-batch)\b/;
  const note = /did not say where its tool is/;
  const offered = [];
  const collect = () => view.drawn().filter((command) => toolWords.test(command)).forEach((command) => offered.push(command));
  view.show('workspaces'); collect();
  assert.match(view.elements.get('#workspaces').innerHTML, note, 'the Workspaces list says why');
  page.state.selectedTabs = new Set(['w1:t1']); page.state.destinationWorkspace = 'w2';
  view.show('workspaces'); collect();
  assert.match(view.elements.get('#move-panel').innerHTML, note, 'the selected-tabs panel says why');
  page.state.selectedTabs = new Set();
  view.show('archives'); collect();
  assert.match(view.elements.get('#archives').innerHTML, note, 'the Archives list says why');
  page.state.selectedArchivedTabs = new Set([`${ARCHIVE_A}::w9J:t2`]);
  view.show('archives'); collect();
  assert.match(view.elements.get('#move-panel').innerHTML, note, 'the restore panel says why');
  assert.match(view.elements.get('#cleanup-all').innerHTML, note, 'the cleanup card says why');
  assert.match(view.elements.get('#archive-all').innerHTML, note, 'the archive all and snapshot cards say why');
  assert.match(view.elements.get('#batches').innerHTML, note, 'the Archive group tab says why');
  assert.deepEqual(offered, [], 'not one tool command is offered');
  // The buttons are there, disabled, so the page does not shift when the server does name its tool.
  const archives = view.elements.get('#archives').innerHTML;
  assert.equal((archives.match(/<button[^>]*disabled[^>]*>Copy (?:restore preview|restore layout|restore \+ resume agents|delete archive)<\/button>/g) || []).length, 8, 'four disabled buttons for each of the 2 archives');
  assert.equal(/Copy move tab left<\/button>/.test(view.elements.get('#workspaces').innerHTML), true);
});

test('a command that is not exactly python3 and one shell word is never used', async () => {
  const bad = ['herdr-organizer', 'python3', 'python3 ', 'python3 /x/y.py; touch /tmp/pwned', 'python3 /x/y.py && id', 'python3 $(id)/y.py', 'python3 /x y/z.py', 'python3 "/x/y.py"', 'sh /x/y.py', ' python3 /x/y.py', 'python3 /x/y.py\n', "python3 '/x/y.py", 'python3 /x/y.py extra', 42, null, ['python3 /x/y.py'], { toString: () => 'python3 /x/y.py' }];
  for (const organizer_command of bad) {
    const view = await bootPage({ routes: { 'snapshot-data': snapshot({ organizer_command }), sessions: [], bundles } });
    view.page.state.selectedTabs = new Set(['w1:t1']);
    view.page.state.destinationWorkspace = 'w2';
    view.show('workspaces');
    view.show('archives');
    const found = view.drawn().filter((command) => /(?:reorder-tab|cleanup-empty-tabs|archive|restore|delete|move-tabs)\b/.test(command));
    assert.deepEqual(found, [], `no command for ${JSON.stringify(organizer_command)}`);
  }
  // A quoted path with a space and an apostrophe is one shell word, so it is used.
  const quoted = "python3 '/Users/o'\\''brien/my tools/workspace-organizer.py'";
  const view = await bootPage({ routes: { 'snapshot-data': snapshot({ organizer_command: quoted }), sessions: [], bundles } });
  view.show('workspaces');
  assert.ok(view.drawn().includes(`${quoted} cleanup-empty-tabs --workspace w1`));
});

test('a server that was not restarted after this page changed is refused, so no sourced command is copied', async () => {
  const old = (tail) => `herdr-organizer ${tail}`;
  const staleRoutes = {
    // The old snapshot has no organizer_command, and its previews still build the sourced function.
    'snapshot-data': snapshot(),
    sessions: [],
    bundles,
    'cleanup-preview': { session: SESSION, generated_at: '', workspaces: [], totals: { workspaces: 0, workspaces_with_empty_tabs: 0, tabs_to_close: 0, workspaces_to_close: 0, protected_tabs: 0, errors: 0 }, commands: { preview_all: `for ws in w1 w2; do ${old(`--session ${SESSION} cleanup-empty-tabs --workspace "$ws"`)}; done`, execute_all: '' } },
    'archive-all-preview': { session: SESSION, to_archive: [], skipped: [], totals: { workspaces: 0, to_archive: 0, skipped: 0, omitted: 0 }, commands: { preview: old(`--session ${SESSION} archive-all`), execute: '', snapshot_preview: old(`--session ${SESSION} archive-all --snapshot`), snapshot: '' } },
    'reconcile-preview': { ...reconcilePreview('herdr-organizer'), commands: { confirm: old(`reconcile-all --bundle ${BUNDLE} --confirm ${BUNDLE}`), confirm_resume: '', confirm_extra_copy: '', rollback_preview: '', rollback: '' } },
    'handoff-restart-command': { ready: [], skipped: [], command: old(`--session ${SESSION} handoff-restart --pane wX:p2:aaaaaaa2 --execute --confirm handoff-restart:${SESSION}:aaaaaaa2`) },
  };
  const view = await bootPage({ routes: staleRoutes });
  view.show('workspaces');
  await view.page.runCleanupPreview();
  await view.page.runArchiveAllPreview();
  await view.page.loadBundles();
  await view.page.previewReconcile();
  view.show('restart');
  const text = view.text();
  assert.match(text, /still builds commands that need a sourced function/, 'the page names the problem and the restart');
  assert.match(text, /bash setup\/organizer-serve\.sh --restart/);
  assert.equal(view.drawn().some((command) => SOURCED.test(command)), false, 'no sourced command is drawn anywhere');
  assert.equal(SOURCED.test(text.replace(/<[^>]*>/g, ' ')), false, 'and none is printed either');
  await assert.rejects(() => view.page.api.run('handoff-restart-command', { panes: [] }), (error) => error.code === 'organizer_stale', 'the handoff and restart command is refused the same way');
  // The server's own preview with the new command is accepted by the same client.
  const fresh = await bootPage({ routes: { 'snapshot-data': snapshot({ organizer_command: TOOL }), 'handoff-restart-command': { ready: [], skipped: [], command: `${TOOL} --session ${SESSION} handoff-restart --pane wX:p2:aaaaaaa2 --execute --confirm handoff-restart:${SESSION}:aaaaaaa2` } } });
  assert.match((await fresh.page.api.run('handoff-restart-command', { panes: [] })).command, /^python3 \/fixture\/tools\/workspace-organizer\.py --session project-a handoff-restart /);
});

test('the page and the server name the sourced function in no command, only in files, keys and routes', () => {
  // Page: with the storage keys, the API routes and the header name taken out, the one place left that writes the word is the
  // pattern that recognizes a server's old commands.
  const left = html.replace(/herdr-organizer-(?:compact-workspaces|compact-context|dismissed-clears)/g, '')
    .replace(/\/api\/herdr-organizer/g, '')
    .replace(/X-Herdr-Organizer-Token/gi, '');
  const lines = left.split('\n').filter((line) => /herdr-organizer/i.test(line));
  assert.equal(lines.length, 1, lines.join('\n'));
  assert.match(lines[0], /LEGACY_COMMAND_PATTERN = /);
  // Server: the one mention left is the name of a socket that cannot exist, not a command.
  const adapter = fs.readFileSync(path.join(__dirname, '..', 'adapter.js'), 'utf8');
  const mentions = adapter.split('\n').filter((line) => line.includes('herdr-organizer'));
  assert.deepEqual(mentions.map((line) => line.trim()), ["const NO_CURRENT_PANE_SOCKET = '/dev/null/herdr-organizer-no-current-pane.sock';"]);
});
