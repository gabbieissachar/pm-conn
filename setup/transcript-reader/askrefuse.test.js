'use strict';

// What the broker refuses (permissions.js): an ask no card could answer is left to the dialog in the pane, and a question or a plan is never answered
// by a bare allow, which answers neither (the dialog stays). Run from the repo root:
//   node --test setup/transcript-reader/askrefuse.test.js
// This suite writes only the asks' record in a temporary folder: no hook file, no key and no port, so it runs on any machine.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const permissionsLib = require('./permissions');

const SESSION = 'aaaaaaaa-1111-4111-8111-111111111111';

function broker(t) {
  const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'ask-refuse-'));
  const permissions = permissionsLib.create({
    enabled: true, file: path.join(folder, 'asks.json'), hookFile: null, listed: () => [SESSION], needPage: false, herdrCheck: false, sweepMs: 0,
  });
  t.after(() => { permissions.close(); fs.rmSync(folder, { recursive: true, force: true }); });
  return permissions;
}

const payload = (tool, input) => ({ hook_event_name: 'PermissionRequest', session_id: SESSION, tool_name: tool, tool_input: input });
const option = (label) => ({ label });

for (const [name, questions] of [
  ['no question', []],
  ['two questions with the same words', [{ question: 'Which?', options: [option('a')] }, { question: 'Which?', options: [option('b')] }]],
  ['an option with no label', [{ question: 'Which?', options: [option('a'), {}] }]],
  ['two options with the same label', [{ question: 'Which?', options: [option('a'), option('a')] }]],
  ['more options than a card holds', [{ question: 'Which?', options: Array.from({ length: 21 }, (_, i) => option(String(i))) }]],
]) {
  test(`a question dialog with ${name} is not taken: the hook is told at once, and no card is opened`, async (t) => {
    const permissions = broker(t);
    const answer = permissions.ask(payload('AskUserQuestion', { questions }));
    assert.deepEqual(permissions.list(SESSION).asks, []);
    assert.deepEqual(permissions.open(), {});
    assert.equal((await answer).decision, 'none');
  });
}

for (const [name, tool, input] of [
  ['a question dialog', 'AskUserQuestion', { questions: [{ question: 'Which colour?', header: 'Colour', options: [option('Green'), option('Blue')], multiSelect: false }] }],
  ['a plan approval', 'ExitPlanMode', { plan: '# Plan\n\nDo nothing.', planFilePath: '/tmp/plan.md' }],
]) {
  test(`${name} is not answered by a bare allow, the answer a permission prompt takes`, async (t) => {
    const permissions = broker(t);
    const answer = permissions.ask(payload(tool, input));
    const [card] = permissions.list(SESSION).asks;
    await assert.rejects(permissions.answer({ id: card.id, shown: card.digest, decision: 'allow' }), (error) => error.status === 400);
    assert.equal(permissions.list(SESSION).asks[0].state, 'open', 'the card stays, and the hook still waits');
    await permissions.answer({ id: card.id, shown: card.digest, decision: 'deny' });
    assert.equal((await answer).decision, 'deny');
  });
}

test('an ordinary tool ask is still taken and answered', async (t) => {
  const permissions = broker(t);
  const answer = permissions.ask(payload('Bash', { command: 'true' }));
  const [card] = permissions.list(SESSION).asks;
  assert.equal(card.state, 'open');
  await permissions.answer({ id: card.id, shown: card.digest, decision: 'allow' });
  assert.deepEqual(await answer, { decision: 'allow' });
});
