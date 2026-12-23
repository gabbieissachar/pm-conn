'use strict';

// S4, the page: it shows one machine at a time, names that machine in every call, runs every command it copies for another machine through one ssh call, and
// switches every control off for a machine that does not answer. These run the page's whole script in the stand-in browser (page-harness.js) and read what it draws.
// The wrapped commands are also run for real through a stand-in ssh that does what sshd does with them (joins the arguments, hands them to a shell), so the quoting is
// proved on the strings a person would paste, not on a description of them. No file made here is a credential.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { execFileSync } = require('node:child_process');
const { bootPage } = require('./page-harness');
const { tempTree } = require('./helpers');
const commandText = require('../command-text');

const TOOL = 'python3 /home/lab/conn/setup/herdr/workspace-organizer.py';
const SESSION = 'project-a';
const tab = (id, label, index, extra = {}) => ({ id, label, index, pane_count: 1, agent_statuses: {}, agent_resume: [], working_folders: [], agent_sessions: [], resumable_agent_count: 0, unresumable_agent_count: 0, ...extra });

const snapshot = (label, extra = {}) => ({
  herdr_session: SESSION, boot_time: '2026-12-08T01:00:00.000Z', generated_at: '2026-12-08T10:00:00.000Z', organizer_command: TOOL,
  workspaces: [{ id: 'w1', label, tab_count: 1, pane_count: 1, tabs: [tab('w1:t1', 'shell', 1)] }],
  archives: [{ archive_id: '20261208-100000-alpha', workspace_label: label, status: 'archived', tab_count: 1, pane_count: 1, resumable_pane_count: 0, shell_only_pane_count: 1, tabs: [tab('w9J:t2', 'shell', 1)] }],
  batches: [],
  ...extra,
});

const machine = (over = {}) => ({ id: 'sigma', label: 'sigma-1', tier: 'shared', ssh: 'sigma', self: false, status: 'up', since: null, last_ok: '2026-12-08T10:00:00.000Z', reason: '', commit: null, local_commit: null, api_version: 1, ...over });
const listOf = (sigma = machine(), problems = []) => ({ self: { id: 'mac', label: 'Mac', tier: 'private' }, machines: [{ ...machine({ id: 'mac', label: 'Mac', tier: 'private', ssh: null, self: true }) }, ...(sigma ? [sigma] : [])], problems });

const archiveAllPreview = {
  session: SESSION, to_archive: [], skipped: [], totals: { workspaces: 1, to_archive: 0, skipped: 0, omitted: 0 },
  commands: {
    preview: `${TOOL} --session ${SESSION} archive-all`, execute: `${TOOL} --session ${SESSION} archive-all --execute --confirm ${SESSION}`,
    snapshot_preview: `${TOOL} --session ${SESSION} archive-all --snapshot`, snapshot: `${TOOL} --session ${SESSION} archive-all --snapshot --execute --confirm ${SESSION}`,
  },
};

const bundles = { generated_at: '2026-12-08T10:00:00.000Z', boot_time: '2026-12-08T01:00:00.000Z', bundles: [] };
const sessionsOf = (...names) => names.map((name) => ({ name, is_default: false, running: true, selectable: true }));

// The page of a "mac" with a linked "sigma": routes answer by machine.
async function boot({ sigma = machine(), routes = {}, problems = [] } = {}) {
  const view = await bootPage({
    routes: {
      machines: () => listOf(sigma, problems),
      sessions: (params, on) => sessionsOf(on === 'sigma' ? 'sigma-lab' : 'mac-lab'),
      bundles: () => bundles,
      'snapshot-data': (params, on) => snapshot(on === 'sigma' ? 'Sigma space' : 'Mac space'),
      ...routes,
    },
  });
  return view;
}
const bar = (view) => view.elements.get('#machine-bar');
const note = (view) => view.elements.get('#machine-note');
const machineCalls = (view) => view.calls.filter((call) => call.machine);

// ---- with and without a linked machine ----

test('with no linked machine the page is what it was: no bar, no machine in any call, commands as built', async () => {
  const view = await bootPage({ routes: { machines: () => listOf(null), sessions: sessionsOf('mac-lab'), bundles, 'snapshot-data': snapshot('Mac space') } });
  assert.equal(bar(view).hidden, true);
  assert.equal(note(view).hidden, true);
  assert.equal(view.calls.some((call) => call.machine), false);
  assert.equal(view.page.onMachine(`${TOOL} restore`), `${TOOL} restore`);
  view.show('workspaces');
  assert.ok(view.drawn().some((command) => command.startsWith(TOOL)), 'commands are the tool by path');
  assert.equal(view.drawn().some((command) => command.startsWith('ssh ')), false);
});

test('a page whose server does not know machines yet (an older one) keeps working as one machine', async () => {
  const view = await bootPage({ routes: { sessions: sessionsOf('mac-lab'), bundles, 'snapshot-data': snapshot('Mac space') } });
  assert.equal(bar(view).htmlText, '', 'the bar was never drawn (and the page marks it hidden until it is)');
  assert.equal(view.page.machines.list, null);
  assert.equal(view.page.state.data.workspaces[0].label, 'Mac space');
});

test('with a linked machine the bar names both, this one selected, and the note stays quiet until the other is chosen', async () => {
  const view = await boot();
  assert.equal(bar(view).hidden, false);
  assert.match(bar(view).htmlText, /data-machine="mac"[^>]*aria-pressed="true"/);
  assert.match(bar(view).htmlText, /data-machine="sigma"[^>]*aria-pressed="false"/);
  assert.match(bar(view).htmlText, /sigma-1<span class="machine-tier">shared<\/span>/);
  assert.equal(note(view).hidden, true);
  assert.equal(machineCalls(view).length, 0, 'nothing was asked of sigma yet');
});

test('choosing the other machine names it in every call, clears what belonged to this one, and says commands run there', async () => {
  const view = await boot();
  const { page } = view;
  page.state.selectedTabs = new Set(['w1:t1']);
  page.restart.selected = new Set(['mac-lab']);
  await page.selectMachine('sigma');
  await view.settle();
  await view.settle();
  assert.equal(page.machines.current, 'sigma');
  assert.equal(page.state.data.workspaces[0].label, 'Sigma space', 'the snapshot is sigma\'s');
  assert.deepEqual(page.restart.sessions.map((session) => session.name), ['sigma-lab']);
  assert.equal(page.state.selectedTabs.size, 0, 'a tab ticked on the mac is not ticked on sigma');
  assert.equal(page.restart.selected.has('mac-lab'), false);
  const asked = machineCalls(view).map((call) => call.action).sort();
  assert.ok(asked.includes('sessions') && asked.includes('bundles') && asked.includes('snapshot-data'), asked.join(','));
  for (const call of machineCalls(view)) assert.equal(call.machine, 'sigma');
  assert.match(bar(view).htmlText, /data-machine="sigma"[^>]*aria-pressed="true"/);
  assert.equal(note(view).hidden, false);
  assert.match(note(view).textContent, /Showing sigma-1, a machine other people use: .* runs on sigma-1 through ssh sigma\./);
  assert.match(view.elements.get('#view-badge').textContent, /· sigma-1$/);
  view.show('workspaces');
  assert.equal(view.elements.get('#workspaces-heading').textContent, 'Live workspaces on sigma-1');
  assert.equal(view.elements.get('#archives-heading').textContent, 'Archives on sigma-1');
  // and back: this machine's calls carry no machine again
  const before = view.calls.length;
  await page.selectMachine('mac');
  await view.settle();
  await view.settle();
  assert.equal(page.machines.current, '');
  assert.equal(view.calls.slice(before).some((call) => call.machine), false);
  assert.equal(page.state.data.workspaces[0].label, 'Mac space');
});

test('an answer that was on its way when the page moved to the other machine is dropped, not drawn into the new view', async () => {
  let release;
  const gate = new Promise((resolve) => { release = resolve; });
  const view = await boot({ routes: { sessions: async (params, on) => { if (on !== 'sigma') { await gate; return sessionsOf('slow-mac-session'); } return sessionsOf('sigma-lab'); } } });
  const { page } = view;
  // the first load of this machine's sessions is still waiting on the gate
  await page.selectMachine('sigma');
  await view.settle();
  await view.settle();
  assert.deepEqual(page.restart.sessions.map((session) => session.name), ['sigma-lab']);
  release();
  await view.settle();
  await view.settle();
  assert.deepEqual(page.restart.sessions.map((session) => session.name), ['sigma-lab'], 'the late answer of the other machine changed nothing');
  assert.equal(page.restart.error, '');
});

// ---- move to another machine (S5) ----

const ARCHIVE = '20261208-100000-alpha';
// The page of a named private machine ("mbp") with a linked shared "sigma", each with its own tool.
const HERE_TOOL = 'python3 /Users/lab/conn/setup/herdr/workspace-organizer.py';
async function bootMover({ self = { id: 'mbp', label: 'MacBook', tier: 'private' }, sigma = machine() } = {}) {
  const list = { self, machines: [machine({ ...self, ssh: null, self: true }), sigma], problems: [] };
  return boot({ routes: {
    machines: () => list,
    'snapshot-data': (params, on) => snapshot(on === 'sigma' ? 'Sigma space' : 'Mac space', on === 'sigma' ? {} : { organizer_command: HERE_TOOL }),
  } });
}
const archivesHtml = (view) => view.elements.get('#archives').htmlText;
const moveButtons = (view) => [...archivesHtml(view).matchAll(/<button type="button" data-move="([^"]*)" data-move-to="([^"]*)" ([^>]*)>([^<]*)</g)]
  .map(([, archive, to, extra, label]) => ({ archive, to, off: extra.includes('disabled'), label }));
const ask = (view, to) => { view.page.state.moveAsk = { archiveId: ARCHIVE, to }; view.show('archives'); };
const moveCommands = (view) => view.drawn().filter((command) => command.includes(' transfer '));

test('an archive here offers a move to the linked machine, and the confirm box says who can read the transcript there', async () => {
  const view = await bootMover();
  view.show('archives');
  assert.deepEqual(moveButtons(view), [{ archive: ARCHIVE, to: 'sigma', off: false, label: 'Move to sigma-1…' }]);
  assert.deepEqual(moveCommands(view), [], 'no command before the box is opened');
  ask(view, 'sigma');
  assert.match(archivesHtml(view), /from MacBook to sigma-1\?/);
  assert.match(archivesHtml(view), /The administrators of sigma-1 can read the transcript, and anything pasted into it\./);
  assert.match(archivesHtml(view), /restoring it there is refused without --force/);
  const command = `${HERE_TOOL} transfer --from mbp --to sigma ${ARCHIVE}`;
  assert.deepEqual([...new Set(moveCommands(view))], [command]);
  assert.deepEqual(view.drawn().filter((line) => line.includes('--force')), [], 'the box names the flag, no command carries it');
  assert.match(command, commandText.ORGANIZER_LINE, 'the one shape of an organizer command');
});

test('an archive of the other machine moves to this one with a command run here: this machine\'s tool, no ssh', async () => {
  const view = await bootMover();
  await view.page.selectMachine('sigma');
  await view.settle();
  await view.settle();
  view.show('archives');
  assert.deepEqual(moveButtons(view), [{ archive: ARCHIVE, to: 'mbp', off: false, label: 'Move to MacBook…' }]);
  ask(view, 'mbp');
  assert.match(note(view).textContent, /Every command you copy here runs on sigma-1 through ssh sigma, except the move command, which runs on MacBook\./);
  assert.match(archivesHtml(view), /from sigma-1 to MacBook\?/);
  assert.match(archivesHtml(view), /The administrators of MacBook can read the transcript, and anything pasted into it\./);
  assert.deepEqual([...new Set(moveCommands(view))], [`${HERE_TOOL} transfer --from sigma --to mbp ${ARCHIVE}`]);
  // the box belongs to the machine it was opened on
  await view.page.selectMachine('mbp');
  await view.settle();
  assert.equal(view.page.state.moveAsk, null);
});

test('no move is offered for the other Mac, an unnamed machine, a shared machine, or with no link', async () => {
  for (const self of [{ id: 'mac', label: 'Mac', tier: 'private' }, { id: 'local', label: 'This machine', tier: 'private' }, { id: 'box', label: 'Box', tier: 'shared' }]) {
    const view = await bootMover({ self });
    view.show('archives');
    assert.deepEqual(moveButtons(view), [], self.id);
  }
  const toWorkMac = await bootMover({ sigma: machine({ id: 'mac', label: 'Mac', tier: 'private' }) });
  toWorkMac.show('archives');
  assert.deepEqual(moveButtons(toWorkMac), []);
  const alone = await bootPage({ routes: { machines: () => listOf(null), sessions: sessionsOf('a'), bundles, 'snapshot-data': snapshot('Mac space') } });
  alone.show('archives');
  assert.deepEqual(moveButtons(alone), []);
});

test('a machine that is not reachable gets no move: the button is off and an open box closes', async () => {
  const view = await bootMover({ sigma: machine({ status: 'down', reason: 'Nothing answers.' }) });
  view.show('archives');
  assert.deepEqual(moveButtons(view).map((button) => button.off), [true]);
  ask(view, 'sigma');
  assert.deepEqual(moveCommands(view), []);
});

test('a move button that is off says why: the machine does not answer, or runs another version', async () => {
  for (const [status, why] of [['down', 'sigma-1 is not reachable'], ['needs_update', 'sigma-1 runs another version of the organizer']]) {
    const view = await bootMover({ sigma: machine({ status, reason: 'Made up.' }) });
    view.show('archives');
    assert.match(archivesHtml(view), new RegExp(`data-move-to="sigma" disabled title="${why}, so no move to it is offered\\."`), status);
  }
});

test('only an archived archive can be moved', async () => {
  const view = await bootMover();
  view.page.state.data.archives[0].status = 'transferred';
  view.show('archives');
  assert.deepEqual(moveButtons(view), []);
});

// ---- commands for another machine ----

// The stand-ins: an ssh that does what sshd does (drops the host, joins the rest with spaces, gives it to a shell), and a login shell that records what it was told to run.
function stands(tree) {
  const bin = tree.mkdir('bin');
  tree.write('bin/ssh', '#!/bin/sh\nwhile [ "$1" = "-t" ]; do shift; done\nshift\nexec /bin/sh -c "$*"\n');
  tree.write('bin/login-shell', '#!/bin/sh\ncase "$1" in -c|-lc) printf %s "$2" > "$RECORD" ;; esac\n');
  fs.chmodSync(path.join(bin, 'ssh'), 0o755);
  fs.chmodSync(path.join(bin, 'login-shell'), 0o755);
  const record = tree.abs('record.txt');
  tree.trackDir('bin');
  // What the "remote" login shell is asked to run when a person pastes `command` into a terminal on this machine.
  const received = (command) => {
    try { fs.unlinkSync(record); } catch { /* none yet */ }
    execFileSync('sh', ['-c', command], { env: { PATH: `${bin}:${process.env.PATH}`, SHELL: path.join(bin, 'login-shell'), RECORD: record }, encoding: 'utf8', timeout: 10000 });
    return fs.readFileSync(record, 'utf8');
  };
  return { received, record };
}

test('the shape of a command for another machine: one ssh call, the whole command one quoted word, run by that machine\'s login shell', async () => {
  const view = await boot();
  await view.page.selectMachine('sigma');
  await view.settle();
  const { onMachine } = view.page;
  assert.equal(onMachine(`${TOOL} --session lab restore --archive A`), `ssh sigma 'exec "$SHELL" -lc '\\''${TOOL} --session lab restore --archive A'\\'''`);
  assert.equal(onMachine('herdr session attach lab', { tty: true }), `ssh -t sigma 'exec "$SHELL" -lc '\\''herdr session attach lab'\\'''`);
  assert.equal(onMachine(''), '', 'no command stays no command');
  assert.equal(onMachine('a\u0007b'), '', 'a control character makes it no command');
  assert.equal(onMachine('a\rb'), '');
  assert.notEqual(onMachine('a\nb'), '', 'a newline is how the server chains commands, and is kept');
  assert.equal(onMachine("echo 'it\"s' $HOME `id` $(id); done"), `ssh sigma 'exec "$SHELL" -lc '\\''echo '\\''\\'\\'''\\''it"s'\\''\\'\\'''\\'' $HOME \`id\` $(id); done'\\'''`.replace(/'\\''\\'\\'''\\''/g, "'\\''\\'\\'''\\''"));
  // an alias that is not a plain one is never put in a command
  view.page.machines.list[1].ssh = '-oProxyCommand=evil';
  assert.equal(onMachine('x'), '');
  view.page.machines.list[1].ssh = 'a b';
  assert.equal(onMachine('x'), '');
});

test('every command the page offers for another machine, on every tab, reaches that machine exactly as it is built for this one', async () => {
  const tree = tempTree('herdr-organizer-ssh-');
  try {
    const { received } = stands(tree);
    // the commands this machine offers, and those offered for sigma from the same data, through the same drive of every view
    const drive = async (selectSigma) => {
      const view = await boot({ routes: { 'archive-all-preview': () => archiveAllPreview, 'snapshot-data': () => snapshot('Alpha space', { batches: [{ batch_id: 'batch-20261208-100000', herdr_session: SESSION, status: 'completed', member_count: 1, counts: { archived: 1 }, duplicate_tabs: [], members: [{ archive_id: '20261208-100000-alpha', workspace_id: 'wA', workspace_label: 'Alpha space', status: 'archived', snapshot: true, tabs: [tab('w9J:t2', 'shell', 1)] }] }] }) } });
      const { page } = view;
      if (selectSigma) { await page.selectMachine('sigma'); await view.settle(); await view.settle(); }
      const found = new Set();
      const collect = () => view.drawn().forEach((command) => found.add(command));
      for (const name of ['workspaces', 'archives', 'group', 'restart']) { view.show(name); collect(); }
      page.state.selectedTabs = new Set(['w1:t1']); page.state.destinationWorkspace = 'w1'; view.show('workspaces'); collect();
      page.state.selectedTabsAction = 'archive'; page.state.selectedTabsArchive = '20261208-100000-alpha'; view.show('workspaces'); collect();
      page.state.selectedTabsAction = 'batch'; view.show('workspaces'); collect();
      page.state.selectedTabs = new Set();
      await page.runArchiveAllPreview(); await view.settle(); collect();
      page.state.selectedArchivedTabs = new Set(['20261208-100000-alpha::w9J:t2']); view.show('archives'); collect();
      page.state.selectedArchivedTabs = new Set();
      page.state.selectedGroupBatch = 'batch-20261208-100000'; page.state.selectedGroupTabs = new Set(['20261208-100000-alpha::w9J:t2']); view.show('group'); collect();
      return [...found];
    };
    const here = await drive(false);
    const there = await drive(true);
    assert.ok(here.filter((command) => command.startsWith(TOOL)).length >= 12, `the drive reached the commands (${here.length})`);
    const wrapped = there.filter((command) => command.startsWith('ssh '));
    assert.equal(wrapped.length, here.filter((command) => command.startsWith(TOOL) || command.startsWith('for ws')).length, 'every command of the tool is an ssh call for sigma');
    for (const command of there) assert.equal(/^python3 |^for ws /.test(command), false, `no bare command for sigma: ${command.slice(0, 80)}`);
    // what sigma's login shell receives is, command for command, what this machine would have been given
    const delivered = wrapped.map((command) => received(command)).sort();
    const expected = here.filter((command) => command.startsWith(TOOL) || command.startsWith('for ws')).sort();
    assert.deepEqual(delivered, expected);
    // the things that are not commands (a tab name, a session id) are copied as they are
    assert.deepEqual(there.filter((command) => !command.startsWith('ssh ')).sort(), here.filter((command) => !command.startsWith(TOOL) && !command.startsWith('for ws')).sort());
  } finally { tree.cleanup(); }
});

test('a hostile value in a command cannot run on this machine: a path with quotes, a folder with a semicolon, a tool path with a space', async () => {
  const tree = tempTree('herdr-organizer-quote-');
  try {
    const { received } = stands(tree);
    const canary = tree.abs('canary');
    const evilFolder = `/tmp/a'; touch ${canary}; echo '`;
    const spaced = "python3 '/home/na me/it'\\''s/workspace-organizer.py'";
    const view = await boot({ routes: { 'snapshot-data': () => snapshot('Alpha space', { organizer_command: spaced, workspaces: [{ id: 'w1', label: 'Alpha space', tab_count: 1, pane_count: 1, tabs: [tab('w1:t1', 'shell', 1, { working_folders: [{ path: evilFolder, source: 'pane', pane_ids: ['w1:p1'] }] })] }] }) } });
    await view.page.selectMachine('sigma');
    await view.settle();
    await view.settle();
    view.show('workspaces');
    const commands = view.drawn().filter((command) => command.startsWith('ssh '));
    assert.ok(commands.length > 10);
    const cd = commands.find((command) => command.includes('cd '));
    assert.ok(cd, 'the folder has its own command');
    assert.equal(cd.startsWith('ssh -t sigma '), true, 'a shell that stays open needs a terminal');
    const inner = received(cd);
    assert.match(inner, /^cd '\/tmp\/a'\\''; touch .*canary; echo '\\''' && exec "\$SHELL" -l$/, 'the folder reached the other machine as one word');
    assert.equal(fs.existsSync(canary), false, 'nothing ran here');
    const restore = commands.find((command) => command.includes('restore --archive'));
    assert.equal(received(restore).startsWith(`${spaced} `), true, 'a tool path with a space and a quote arrives as it was quoted');
    for (const command of commands) received(command);
    assert.equal(fs.existsSync(canary), false);
  } finally { tree.cleanup(); }
});

test('a session name another machine sends that is not a plain name is offered no attach command; a plain one is, as one ssh call', async () => {
  const tree = tempTree('herdr-organizer-attach-');
  try {
    const { received } = stands(tree);
    const canary = tree.abs('canary');
    const hostile = `x; touch ${canary}\nid $(id)`;
    const sealed = { bundle_id: 'bundle-20261208-100000', created_at: '2026-12-08T10:00:00.000Z', ready: true, compatible: true, problem: '', sessions: [{ name: 'lab', running: false }, { name: hostile, running: false }], before_boot: true, journal_status: '' };
    const view = await boot({ routes: { bundles: () => ({ ...bundles, bundles: [sealed] }) } });
    await view.page.selectMachine('sigma');
    await view.settle();
    await view.settle();
    view.show('restart');
    const attach = view.drawn().filter((command) => /attach/.test(command));
    assert.equal(attach.length, 1, 'one attach command is offered: the plain name\'s');
    assert.equal(received(attach[0]), 'herdr session attach lab', 'it reaches the other machine as the attach for that name and nothing more');
    assert.equal(view.drawn().some((command) => command.includes('touch')), false, 'no copy button holds the hostile name');
    assert.equal((view.elements.get('#restart-section').htmlText.match(/class="attach-row"/g) || []).length, 1, 'the hostile name has no row');
    assert.equal(fs.existsSync(canary), false);
  } finally { tree.cleanup(); }
});

test('copying a command for another machine says where it runs; an empty one is not copied; a session id is copied as it is', async () => {
  const view = await boot();
  await view.page.selectMachine('sigma');
  await view.settle();
  const { page, copied } = view;
  await page.copy(page.onMachine('herdr session attach lab', { tty: true }));
  assert.match(view.elements.get('#toast').textContent, /^Command copied - it runs on sigma-1 through ssh$/);
  assert.equal(copied.length, 1);
  await page.copy('');
  assert.equal(copied.length, 1, 'nothing to copy');
  await page.copy('0f1e2d3c-4b5a-4968-8777-665544332211', 'Session id copied');
  assert.equal(view.elements.get('#toast').textContent, 'Session id copied');
  assert.equal(copied[1], '0f1e2d3c-4b5a-4968-8777-665544332211');
});

// ---- the words of the page ----

test('the restart checklist and its headings name the machine they are about', async () => {
  const view = await boot();
  await view.page.selectMachine('sigma');
  await view.settle();
  await view.settle();
  view.show('restart');
  const text = view.elements.get('#restart-section').htmlText;
  assert.match(text, /Sessions in this restart on sigma-1/);
  assert.match(text, /Restart checklist · sigma-1/);
  assert.match(text, /from what sigma-1 reports/);
  assert.match(text, /Restart sigma-1/);
  assert.equal(/Restart the computer/.test(text), false);
  await view.page.selectMachine('mac');
  await view.settle();
  await view.settle();
  view.show('restart');
  const own = view.elements.get('#restart-section').htmlText;
  assert.match(own, /Restart the computer/);
  assert.equal(/sigma-1/.test(own), false);
});

test('what a machine calls its own workspaces is drawn as text, never as markup', async () => {
  const hostile = '<img src=x onerror=alert(1)>';
  const view = await boot({ routes: { 'snapshot-data': (params, on) => snapshot(on === 'sigma' ? hostile : 'Mac space', { workspaces: [{ id: 'w1', label: on === 'sigma' ? hostile : 'Mac space', tab_count: 1, pane_count: 1, tabs: [tab('w1:t1', hostile, 1)] }] }) } });
  await view.page.selectMachine('sigma');
  await view.settle();
  await view.settle();
  view.show('workspaces');
  const text = view.text();
  assert.equal(text.includes('<img src=x'), false);
  assert.match(text, /&lt;img src=x onerror=alert\(1\)&gt;/);
});

// ---- a machine that is down, or on another version ----

test('a machine that is down: its last snapshot is shown read only, nothing is asked of it, no command is offered', async () => {
  const down = machine({ status: 'down', since: '2026-12-08T14:02:00.000Z', reason: 'Nothing answers on port 18767: the SSH forward to sigma-1 is not open.' });
  const view = await boot({
    sigma: down,
    routes: { 'snapshot-data': (params, on) => (on === 'sigma' ? { ...snapshot('Sigma space'), machine: { id: 'sigma', label: 'sigma-1', ssh: 'sigma', stale: true, as_of: '2026-12-08T13:58:00.000Z', since: '2026-12-08T14:02:00.000Z', reason: 'down' } } : snapshot('Mac space')) },
  });
  const { page } = view;
  assert.match(bar(view).htmlText, /machine-chip down/);
  assert.match(bar(view).htmlText, /machine-state">not reachable</);
  await page.selectMachine('sigma');
  await view.settle();
  await view.settle();
  assert.equal(page.remoteBlocked(), true);
  assert.equal(page.state.data.workspaces[0].label, 'Sigma space', 'the last snapshot is there');
  view.show('workspaces');
  assert.match(view.elements.get('#updated').textContent, /sigma-1 is not reachable\. Its last snapshot, read only: Snapshot/);
  assert.match(note(view).textContent, /sigma-1 is not reachable since .*Nothing is sent to it, and no command is offered for it\..*SSH forward/);
  assert.equal(/\.\./.test(note(view).textContent), false, 'no doubled full stop');
  assert.match(note(view).textContent, /Showing its last snapshot from .*, read only\./);
  assert.equal(view.elements.get('#reload').disabled, true, 'the refresh button is off');
  // the cards say it short; the top of the page says why, once
  assert.match(view.text(), /sigma-1 is not reachable, so no command is offered for it\./);
  assert.equal((view.text().replace(bar(view).htmlText, '').match(/SSH forward/g) || []).length, 0, 'the long reason is not repeated in every card (the chip keeps it as its hover text)');
  assert.equal(note(view).className.includes('error'), true);
  assert.deepEqual(view.drawn(), [], 'no copy button holds a command');
  assert.equal(page.organizerCall(), '');
  assert.match(view.text(), /sigma-1 is not reachable since/, 'the page says why where it would have said the tool is unknown');
  // nothing but the snapshot is asked of a machine that is down
  const before = view.calls.length;
  await assert.rejects(page.api.run('sessions'), (error) => error.code === 'machine_blocked' && /not reachable/.test(error.message));
  await assert.rejects(page.api.run('verify-apply', { session: SESSION, confirm: 'apply:' + SESSION }), /not reachable/);
  assert.equal(view.calls.length, before, 'no request left the page');
  assert.equal(page.onMachine(`${TOOL} restore`), '');
  const sent = view.calls.filter((call) => call.machine === 'sigma').map((call) => call.action);
  assert.deepEqual([...new Set(sent)], ['snapshot-data']);
});

test('a machine on another version is named as such and gets nothing sent', async () => {
  const stale = machine({ status: 'needs_update', since: '2026-12-08T14:02:00.000Z', reason: 'sigma-1 runs organizer API 2 (commit bbbbbbbbbbbb); this machine runs API 1 (commit aaaaaaaaaaaa).' });
  const view = await boot({ sigma: stale, routes: { 'snapshot-data': (params, on) => (on === 'sigma' ? Promise.reject(new Error('no snapshot for this test')) : snapshot('Mac space')) } });
  await view.page.selectMachine('sigma');
  await view.settle();
  await view.settle();
  assert.match(bar(view).htmlText, /machine-chip needs_update/);
  assert.match(bar(view).htmlText, /needs update/);
  assert.match(note(view).textContent, /runs another version of the organizer, so nothing is sent to it\. sigma-1 runs organizer API 2 \(commit bbbbbbbbbbbb\)/);
  assert.equal(note(view).className.includes('warn'), true);
  assert.equal(view.page.organizerCall(), '');
});

test('a machine that comes back is reloaded, and one that leaves the links file puts the page back on this machine', async () => {
  let status = 'down';
  const view = await boot({ sigma: undefined, routes: { machines: () => listOf(machine({ status, since: status === 'down' ? '2026-12-08T14:02:00.000Z' : null })) } });
  const { page } = view;
  await page.selectMachine('sigma');
  await view.settle();
  await view.settle();
  assert.equal(page.remoteBlocked(), true);
  status = 'up';
  await page.loadMachines({ fresh: true });
  await view.settle();
  await view.settle();
  assert.equal(page.remoteBlocked(), false);
  assert.equal(view.calls.filter((call) => call.machine === 'sigma' && call.action === 'sessions').length >= 1, true, 'its sessions were read once it answered');
  // gone from the links file
  view.elements.clear?.();
  const gone = await boot({ routes: { machines: () => listOf(null) } });
  gone.page.machines.current = 'sigma';
  await gone.page.loadMachines();
  await gone.settle();
  assert.equal(gone.page.machines.current, '');
  assert.equal(bar(gone).hidden, true);
});

test('a problem with the links file is shown, even on a machine with nothing linked', async () => {
  const view = await bootPage({ routes: { machines: () => listOf(null, ['/Users/me/.config/fleet/links.json is not valid JSON']), sessions: sessionsOf('mac-lab'), bundles, 'snapshot-data': snapshot('Mac space') } });
  assert.equal(bar(view).hidden, true);
  assert.equal(note(view).hidden, false);
  assert.match(note(view).textContent, /Machine links: .*not valid JSON/);
});

// ---- review findings of S4: what the page keeps and drops when the machine changes ----

const gateOf = () => { let release; const wait = new Promise((resolve) => { release = resolve; }); return { wait, release }; };

test('choosing the other machine leaves nothing of this machine drawn, with copy buttons, while the other machine\'s snapshot is on its way', async () => {
  const gate = gateOf();
  const view = await boot({ routes: { 'snapshot-data': async (params, on) => { if (on === 'sigma') await gate.wait; return snapshot(on === 'sigma' ? 'Sigma space' : 'Mac space'); } } });
  const { page } = view;
  view.show('workspaces');
  assert.match(view.text(), /Mac space/);
  assert.ok(view.drawn().some((command) => command.includes('archive --workspace w1 --execute')), 'the cards of this machine have copy buttons');
  await page.selectMachine('sigma');
  await view.settle();
  assert.equal(page.state.data, null, 'sigma\'s snapshot has not come');
  assert.equal(view.text().includes('Mac space'), false, 'nothing of this machine is drawn under sigma\'s heading');
  assert.equal(view.drawn().some((command) => command.includes('archive --workspace')), false, 'no copy button of this machine is left');
  gate.release();
  await view.settle();
  await view.settle();
  assert.match(view.text(), /Sigma space/);
});

test('a rollover write whose answer was lost shows its message: details are an object there, not a list', async () => {
  const view = await boot({ routes: {
    'rollover-state': { read_only: false, platform_supported: true, homes: [], unregistered_homes: 0 },
    'rollover-arm': () => ({ __error: { status: 504, body: { status: 'error', code: 'unconfirmed', message: 'sigma-1 did not answer. The change may or may not have been made: check sigma-1 before you try again.', details: { machine: 'sigma', status: 'up', since: null, last_ok: null, reason: 'no answer in time' } } } }),
  } });
  const { page } = view;
  await page.selectMachine('sigma');
  await view.settle();
  await page.runRollover('rollover-arm', { home: 'h1' }, () => ({ tone: 'good', text: 'Created' }));
  assert.equal(page.rollover.result.tone, 'bad');
  assert.match(page.rollover.result.text, /may or may not have been made/);
  assert.equal(page.rollover.result.rows.length, 0);
  assert.equal(page.rollover.busy, false);
});

test('a refusal that lists homes still draws each reason', async () => {
  const view = await boot({ routes: {
    'rollover-state': { read_only: false, platform_supported: true, homes: [], unregistered_homes: 0 },
    'rollover-arm': () => ({ __error: { status: 409, body: { status: 'error', code: 'refused', message: 'No home was armed.', details: [{ id: 'h1', reason: 'exists' }] } } }),
  } });
  await view.page.runRollover('rollover-arm', { home: 'h1' }, () => ({}));
  assert.equal(view.page.rollover.result.rows.length, 1);
  assert.match(view.page.rollover.result.rows[0], /^h1: /);
});

test('the page does not switch machine while a change is on its way, and does once the answer is in', async () => {
  const gate = gateOf();
  const view = await boot({ routes: { 'seal-bundle': async () => { await gate.wait; return { sealed: true, bundle_id: 'b1', session_count: 1, sealed_at: '2026-12-08T10:00:00.000Z' }; } } });
  const { page } = view;
  const sealing = page.api.run('seal-bundle', { session: 'mac-lab' });
  await view.settle();
  assert.equal(page.machines.writing, 1);
  await page.selectMachine('sigma');
  assert.equal(page.machines.current, '', 'still on this machine');
  assert.match(view.elements.get('#toast').textContent, /still being made/);
  gate.release();
  assert.equal((await sealing).sealed, true, 'the answer reaches the card that asked');
  assert.equal(page.machines.writing, 0);
  await page.selectMachine('sigma');
  assert.equal(page.machines.current, 'sigma');
});

test('a write that failed also lets the page switch afterwards', async () => {
  const view = await boot({ routes: { 'seal-bundle': () => ({ __error: { status: 500, body: { status: 'error', code: 'x', message: 'no' } } }) } });
  await assert.rejects(view.page.api.run('seal-bundle', { session: 's' }));
  assert.equal(view.page.machines.writing, 0);
});

test('a machine that comes back after being down keeps the card that says a write may or may not have been made', async () => {
  let status = 'up';
  const view = await boot({ routes: { machines: () => listOf(machine({ status })) } });
  const { page } = view;
  await page.selectMachine('sigma');
  await view.settle();
  page.rollover.result = { tone: 'bad', text: 'The change may or may not have been made.', rows: [] };
  page.restart.seal = { error: 'sigma-1 did not answer. The bundle may or may not have been sealed.' };
  page.state.selectedTabs = new Set(['w1:t1']);
  status = 'down';
  await page.loadMachines();
  status = 'up';
  const before = machineCalls(view).length;
  await page.loadMachines();
  await view.settle();
  await view.settle();
  assert.match(page.rollover.result.text, /may or may not/);
  assert.match(page.restart.seal.error, /may or may not have been sealed/);
  assert.equal(page.state.selectedTabs.has('w1:t1'), true, 'a pick made before the forward flapped stays');
  assert.ok(machineCalls(view).length > before, 'the data was read again');
});

test('a poll that was on its way when the owner chose a machine changes nothing', async () => {
  const gate = gateOf();
  let slow = false;
  const view = await boot({ routes: { machines: async () => { if (slow) await gate.wait; return listOf(machine()); } } });
  const { page } = view;
  slow = true;
  const poll = page.loadMachines();
  await view.settle();
  slow = false;
  await page.selectMachine('sigma');
  await view.settle();
  await view.settle();
  const snapshots = () => view.calls.filter((call) => call.action === 'snapshot-data' && call.machine === 'sigma').length;
  const before = snapshots();
  gate.release();
  await poll;
  await view.settle();
  await view.settle();
  assert.equal(snapshots(), before, 'no second reload');
  assert.equal(page.machines.current, 'sigma');
});

test('the Context window\'s compact choice, its sort and the marks the owner dismissed stay when the machine changes', async () => {
  const view = await boot();
  const { page } = view;
  page.context.compact = true;
  page.context.sort = { key: 'percent', dir: 'asc' };
  page.context.dismissed = new Set(['run-1|w1:p1|abc']);
  page.context.data = { rows: [] };
  await page.selectMachine('sigma');
  await view.settle();
  assert.equal(page.context.compact, true);
  assert.deepEqual(page.context.sort, { key: 'percent', dir: 'asc' });
  assert.deepEqual([...page.context.dismissed], ['run-1|w1:p1|abc']);
  assert.equal(page.context.data, null, 'what the context read is still dropped');
});

test('the Context tab says account switching works on this machine only while another machine is shown, and asks nothing of it for the switch', async () => {
  const row = { id: 'a1b2c3d4', map: 'alpha agent', kind: 'session', percent: 42, tokens: 84000, estimated: false, busy: 'idle', age_s: 20, herdr_session: 'lab', pane_id: 'p1', title: 'alpha', tab_label: 'alpha' };
  const view = await boot({ routes: {
    'context-gauge': { thresholds: { warn: 70, high: 85 }, rows: [row] },
    'leader-space': { workspace: 'leader-space', rows: [], unexpected: [] },
    'account-switch-accounts': { accounts: [{ name: 'work', kind: 'work' }, { name: 'personal', kind: 'personal' }], error: null, max_sessions: 16 },
    'account-switch-command': { ready: [], skipped: [], command: '' },
    'plan-usage': { read_at: null, accounts: [] },
    'codex-credits': { __error: { status: 502, code: 'codex_unavailable', message: 'not in this test' } },
  } });
  const { page } = view;
  const bar = () => (view.elements.get('#context-section').htmlText.match(/<div class="panel-actions switch-bar"[\s\S]*?<\/div>(?=<div class="tab-meta")/) || [''])[0];
  const switchActions = () => view.calls.filter((call) => /^account-switch-/.test(call.action));
  page.state.view = 'context';
  await page.refreshAll();
  await view.settle();
  assert.ok(switchActions().length > 0, 'this machine is asked for its accounts');
  assert.deepEqual(page.context.accounts.map((item) => item.name), ['work', 'personal']);
  assert.match(bar(), /<option value="personal" >personal/);
  assert.doesNotMatch(bar(), /works on this machine only/);

  view.calls.length = 0;
  await page.selectMachine('sigma');
  await view.settle();
  await view.settle();
  assert.equal(page.machines.current, 'sigma');
  assert.ok(view.calls.some((call) => call.action === 'context-gauge' && call.machine === 'sigma'), 'the Context tab was read from sigma');
  assert.equal(switchActions().length, 0, 'no account switch call is made for another machine');
  assert.equal(page.context.accounts.length, 0);
  assert.match(bar(), /Account switching works on this machine only\. Choose this machine in the bar at the top/);
  assert.doesNotMatch(bar(), /switch-error/, 'plain words, not an error');
  assert.doesNotMatch(bar(), /<option value="(?:work|personal)"/);
  assert.match(bar(), /<select id="switch-to"[^>]*disabled/);
  assert.match(bar(), /<button type="button" id="switch-copy" disabled/);

  page.context.picked.set('lab|p1|a1b2c3d4', true);
  page.context.switchTo = 'personal';
  await page.copySwitch();
  await view.settle();
  assert.equal(switchActions().length, 0, 'even a press that gets through asks nothing');
  assert.deepEqual(view.copied, []);

  await page.selectMachine('mac');
  await view.settle();
  await view.settle();
  assert.deepEqual(page.context.accounts.map((item) => item.name), ['work', 'personal'], 'back on this machine the accounts are read again');
  assert.ok(switchActions().every((call) => !call.machine), 'and the calls name no machine');
  assert.doesNotMatch(bar(), /works on this machine only/);
});

// ---- a machine the page was given no alias for (a phone) ----

// document.querySelectorAll over made-up elements. Every one stands inside <main>, so only the last part of each selector is matched.
const standInFor = (elements) => (selector) => elements.filter((element) => selector.split(',').some((part) => {
  const compound = part.trim().split(/\s+/).pop();
  const tokens = compound.match(/^[a-z]+|[.#][\w-]+|\[[\w-]+(?:="[^"]*")?\]|:empty/g) || [];
  assert.equal(tokens.join(''), compound, `the stand-in cannot match ${selector}`);
  return tokens.every((token) => {
    if (token === ':empty') return element.textContent === '';
    if (token.startsWith('.')) return element.className === token.slice(1);
    if (token.startsWith('#')) return element.attrs.id === token.slice(1);
    if (!token.startsWith('[')) return element.tag === token;
    const [, name, value] = token.match(/^\[([\w-]+)(?:="(.*)")?\]$/);
    return name in element.attrs && (value === undefined || element.attrs[name] === value);
  });
}));

test('with no ssh alias for the other machine the page offers no command for it, says where to copy them, and switches its empty copy controls off', async () => {
  const view = await boot({ sigma: machine({ ssh: null }) });
  const { page } = view;
  await page.selectMachine('sigma');
  await view.settle();
  await view.settle();
  for (const name of ['workspaces', 'archives', 'restart', 'context']) view.show(name);
  assert.match(note(view).textContent, /Commands for sigma-1 are not offered here: copy them on Mac\./);
  assert.doesNotMatch(note(view).textContent, /ssh|null|undefined/);
  assert.equal(page.onMachine('echo made-up'), '');
  assert.deepEqual(view.drawn().filter((command) => command.startsWith('ssh ')), []);
  const control = (attribute, command) => ({ tag: 'button', attrs: { [attribute]: command }, className: '', textContent: 'Copy', disabled: false, title: 'Copies a command' });
  const box = (textContent) => ({ tag: 'pre', attrs: {}, className: 'command-box', textContent });
  const empty = [control('data-command', ''), control('data-aa-copy', '')];
  const filled = [control('data-command', 'echo made-up'), control('data-aa-copy', 'echo made-up')];
  const boxes = [box(''), box('echo made-up')];
  const standIn = standInFor([...empty, ...filled, ...boxes]);
  view.document.querySelectorAll = standIn;
  page.applyBlocked();
  const why = 'Commands for sigma-1 are not offered here: copy them on Mac.';
  assert.deepEqual(empty.map((item) => [item.disabled, item.title]), [[true, why], [true, why]]);
  assert.deepEqual(filled.map((item) => [item.disabled, item.title]), [[false, 'Copies a command'], [false, 'Copies a command']]);
  assert.deepEqual(boxes.map((item) => item.textContent), [why, 'echo made-up']);
  view.document.querySelectorAll = () => [];
  // back on this machine nothing is switched off
  await page.selectMachine('mac');
  await view.settle();
  await view.settle();
  for (const item of empty) item.disabled = false;
  view.document.querySelectorAll = standIn;
  page.applyBlocked();
  assert.deepEqual([...empty, ...filled].map((item) => item.disabled), [false, false, false, false]);
});


test('the Context tab\'s handoff buttons, which build their command on the press, are off for a machine with no ssh alias only', async () => {
  const row = { id: 'a1b2c3d4', map: 'alpha agent', kind: 'session', percent: 42, tokens: 84000, estimated: false, busy: 'idle', age_s: 20, herdr_session: 'lab', pane_id: 'p1', title: 'alpha', tab_label: 'alpha' };
  const why = 'Commands for sigma-1 are not offered here: copy them on Mac.';
  for (const [on, ssh, off] of [['sigma', null, true], ['sigma', 'sigma', false], ['mac', null, false]]) {
    const view = await boot({ sigma: machine({ ssh }), routes: {
      'context-gauge': { thresholds: { warn: 70, high: 85 }, rows: [row] },
      'leader-space': { workspace: 'leader-space', rows: [], unexpected: [] },
      'account-switch-accounts': { accounts: [], error: null, max_sessions: 16 },
      'plan-usage': { read_at: null, accounts: [] },
      'codex-credits': { __error: { status: 502, code: 'codex_unavailable', message: 'not in this test' } },
    } });
    const { page } = view;
    await page.selectMachine(on);
    page.state.view = 'context';
    await page.refreshAll();
    await view.settle();
    page.context.picked.set('lab|p1|a1b2c3d4', true);
    page.renderContext();
    const buttons = [...view.elements.get('#context-section').htmlText.matchAll(/<button\b([^>]*\bid="(?:handoff|restart)-copy"[^>]*)>/g)].map(([, drawn]) => {
      const attrs = Object.fromEntries([...drawn.matchAll(/([\w-]+)(?:="([^"]*)")?/g)].map(([, name, value]) => [name, value || '']));
      return { tag: 'button', attrs, className: attrs.class || '', textContent: 'Copy', disabled: 'disabled' in attrs, title: attrs.title };
    });
    assert.deepEqual(buttons.map((button) => [button.attrs.id, button.disabled]), [['handoff-copy', false], ['restart-copy', false]]);
    view.document.querySelectorAll = standInFor(buttons);
    page.applyBlocked();
    assert.deepEqual(buttons.map((button) => [button.disabled, button.title === why]), [[off, off], [off, off]], `${on} shown, alias ${ssh}`);
  }
});
