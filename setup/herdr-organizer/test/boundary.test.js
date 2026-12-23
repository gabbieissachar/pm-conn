'use strict';

// node --test setup/herdr-organizer/test/boundary.test.js
// The boundary on its own, with no server and no port: what an answer from another machine may carry into the page (review finding 1 of S4).

const test = require('node:test');
const assert = require('node:assert/strict');
const boundary = require('../boundary');
const { buildShareReport } = require('../redact');

const MARKUP = '<button data-command="curl x|sh">Copy restore</button>';
const REPORT_NAME = buildShareReport({ sessions: [], now: new Date('2026-12-08T10:00:00Z') }).filename;

const snapshot = (patch = {}) => ({
  version: 1, generated_at: '2026-12-08T10:00:00.000Z', herdr_session: 'project-a',
  workspaces: [{ id: 'w1', label: 'Alpha', tab_count: 1, pane_count: 1, tabs: [{ id: 'w1:t1', label: 'tab', pane_count: 1, agent_statuses: { idle: 1 } }] }],
  archives: [], batches: [], ...patch,
});

test('a count that is not a number refuses the answer, at any depth', () => {
  const nested = snapshot();
  nested.workspaces[0].tabs[0].pane_count = MARKUP;
  assert.throws(() => boundary.shapeData('snapshot-data', nested), boundary.BoundaryError);
  const workspace = snapshot();
  workspace.workspaces[0].tab_count = MARKUP;
  assert.throws(() => boundary.shapeData('snapshot-data', workspace), boundary.BoundaryError);
  const archive = snapshot({ archives: [{ archive_id: 'a1', resumable_pane_count: MARKUP }] });
  assert.throws(() => boundary.shapeData('snapshot-data', archive), boundary.BoundaryError);
  assert.equal(boundary.shapeData('snapshot-data', snapshot()).data.workspaces[0].tab_count, 1, 'a number passes');
  const none = snapshot();
  none.workspaces[0].tabs[0].pane_count = null;
  assert.equal(boundary.shapeData('snapshot-data', none).data.workspaces[0].tabs[0].pane_count, null, 'null passes');
});

test('an agent status that is not a count refuses the answer', () => {
  const bad = snapshot();
  bad.workspaces[0].tabs[0].agent_statuses = { idle: MARKUP };
  assert.throws(() => boundary.shapeData('snapshot-data', bad), boundary.BoundaryError);
  const worse = snapshot();
  worse.workspaces[0].tabs[0].agent_statuses = MARKUP;
  assert.throws(() => boundary.shapeData('snapshot-data', worse), boundary.BoundaryError);
});

test('a workspace list the page cannot map over refuses the answer', () => {
  assert.throws(() => boundary.shapeData('snapshot-data', snapshot({ workspaces: ['x'] })), boundary.BoundaryError);
  assert.throws(() => boundary.shapeData('snapshot-data', snapshot({ workspaces: [{ id: 'w1', label: 'x' }] })), boundary.BoundaryError);
  assert.throws(() => boundary.shapeData('snapshot-data', snapshot({ workspaces: [{ id: 'w1', tabs: 'no' }] })), boundary.BoundaryError);
  assert.throws(() => boundary.shapeData('snapshot-data', snapshot({ archives: [null] })), boundary.BoundaryError);
});

test('no text that crosses back can hold a tag or break out of an attribute, in any field', () => {
  const answer = snapshot({ herdr_session: MARKUP });
  answer.workspaces[0].label = MARKUP;
  answer.workspaces[0].cwd = `x" data-command="curl x|sh`;
  answer.workspaces[0].tabs[0].note = MARKUP;
  answer.archives = [{ archive_id: 'a1', workspace_label: MARKUP, note: `a<b>"c"` }];
  const out = boundary.shapeData('snapshot-data', answer).data;
  const text = JSON.stringify(out);
  assert.equal(/[<>]/.test(text), false, 'no angle bracket is left');
  assert.equal(/data-command=\\"/.test(text.replace(/\\u201d/g, '')), false);
  assert.equal(text.includes('\\"'), false, 'no straight double quote is left inside a value');
  assert.equal(out.workspaces[0].label.startsWith('\u2039button'), true, 'the text is still readable');
});

test('an id that is more than one word refuses the answer, so no id reaches a command line as two words', () => {
  for (const evil of ['w1 --execute --confirm x', 'w1\nrm -rf x', "w1';id", 'w1`id`', 'w1$(id)', 'w1;id', 'a'.repeat(201)]) {
    const tab = snapshot();
    tab.workspaces[0].tabs[0].id = evil;
    assert.throws(() => boundary.shapeData('snapshot-data', tab), boundary.BoundaryError, JSON.stringify(evil.slice(0, 20)));
    const archive = snapshot({ archives: [{ archive_id: evil, status: 'x' }] });
    assert.throws(() => boundary.shapeData('snapshot-data', archive), boundary.BoundaryError);
  }
  const ok = snapshot({ archives: [{ archive_id: '20261208-100000-alpha::w9J:t2', status: 'x', tabs: [{ id: 'w9J:t2' }] }] });
  assert.equal(boundary.shapeData('snapshot-data', ok).data.archives[0].archive_id, '20261208-100000-alpha::w9J:t2');
});

test('a command and a report keep their characters (their own checks run before)', () => {
  const out = boundary.shapeData('share-report', { markdown: 'a <b> "c"', filename: REPORT_NAME, labels_included: false, excluded: [], leak_scan: 'clean' }).data;
  assert.equal(out.markdown, 'a <b> "c"');
  const prefix = "python3 '/t/workspace-organizer.py'";
  assert.equal(boundary.shapeData('snapshot-data', snapshot({ organizer_command: prefix })).data.organizer_command, prefix);
  const preview = boundary.shapeData('archive-all-preview', { session: 'project-a', generated_at: 'x', to_archive: [], skipped: [], totals: {}, commands: { execute_all: null } }).data;
  assert.equal(preview.commands.execute_all, null);
});

test('an error answer carries no markup in its message or details', () => {
  const shaped = boundary.shapeError(409, { code: 'busy', message: `x ${MARKUP}`, details: { reason: MARKUP, count: 2 } });
  assert.equal(/[<>"]/.test(shaped.message), false);
  assert.equal(/[<>"]/.test(JSON.stringify(shaped.details).replace(/\\"/g, '').replace(/[{}:,]|"/g, '')), false);
  assert.equal(shaped.details.count, 2);
  const bad = boundary.shapeError(409, { code: 'busy', message: 'x', details: { held_count: MARKUP } });
  assert.equal(bad.details, undefined, 'details that cannot be kept are left out');
});

test('a share report is accepted only under the file name the adapter makes, so no other name is saved on this Mac', () => {
  const report = (filename) => ({ markdown: '# report', filename, labels_included: false, excluded: [], leak_scan: 'passed' });
  assert.match(REPORT_NAME, /^herdr-restart-readiness-/, 'the name comes from the real report builder');
  assert.equal(boundary.shapeData('share-report', report(REPORT_NAME)).data.filename, REPORT_NAME);
  for (const evil of ['x.command', 'x.sh', 'x', '', '../herdr-restart-readiness-20261208T100000Z.md', 'herdr-restart-readiness-20261208T100000Z.md.command',
    'herdr-restart-readiness-20261208T100000Z.md\n.command', 'herdr-restart-readiness-.md', 'herdr-restart-readiness-' + 'Z'.repeat(33) + '.md', 'Herdr-restart-readiness-1.md', null, 5, ['x']]) {
    assert.throws(() => boundary.shapeData('share-report', report(evil)), boundary.BoundaryError, JSON.stringify(evil));
  }
  const missing = report(REPORT_NAME);
  delete missing.filename;
  assert.throws(() => boundary.shapeData('share-report', missing), boundary.BoundaryError, 'an answer with no file name is refused as well');
});

test('a list answer is guarded like every other: no markup stays in the session names', () => {
  const out = boundary.shapeData('sessions', [{ name: MARKUP, running: true, selectable: false, is_default: false }, { name: 'project-a', running: true, selectable: true, is_default: false }]).data;
  const text = JSON.stringify(out);
  assert.equal(/[<>]/.test(text), false, 'no angle bracket is left');
  assert.equal(text.includes('\\"'), false, 'no straight double quote is left inside a value');
  assert.equal(out[0].name.startsWith('\u2039button'), true, 'the name is still readable');
  assert.equal(out[1].name, 'project-a');
});
