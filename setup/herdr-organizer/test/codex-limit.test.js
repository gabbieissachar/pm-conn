'use strict';

// The owner's monthly Codex limit is a setting (~/.config/conn/codex-credits.json), not a number in the code. The sign-in is made up and stays in memory: the
// read of the sign-in file is answered here, so no file shaped like a credential is ever written, and curl is a stand-in.

const test = require('node:test');
const assert = require('node:assert/strict');
const fsp = require('fs/promises');
const path = require('path');
const { createAdapter } = require('../adapter');
const { tempTree } = require('./helpers');

const SETTINGS = 'home/.config/conn/codex-credits.json';

// One reading with `settings` as the text of the settings file (undefined: no file). Every requested day carries one credit.
async function reading(t, settings) {
  const tree = tempTree('codex-limit-');
  tree.mkdir('home');
  if (settings !== undefined) tree.write(SETTINGS, settings);
  const signIn = path.join(tree.abs('codex'), 'auth.json');
  const real = fsp.readFile;
  t.mock.method(fsp, 'readFile', (file, ...rest) => (file === signIn ? Promise.resolve(JSON.stringify({ tokens: { access_token: 'made-up', account_id: 'made-up' } })) : real(file, ...rest)));
  const calls = [];
  const runner = async (file, args, options) => {
    calls.push(file);
    const [, start, end] = /start_date=(\d{4}-\d{2}-\d{2})&end_date=(\d{4}-\d{2}-\d{2})/.exec(options.input);
    const data = [];
    for (let day = start; day <= end; day = new Date(Date.parse(`${day}T00:00:00Z`) + 86400000).toISOString().slice(0, 10)) data.push({ date: day, values: { m: 1 } });
    return { code: 0, stdout: `${JSON.stringify({ breakdown: 'model', data })}\n200`, stderr: '', timedOut: false, truncated: false };
  };
  const adapter = createAdapter({ toolRoot: '/fixture/tools', runner, env: { CODEX_HOME: tree.abs('codex') }, fmHome: '/fixture/fm', gaugeScript: '/fixture/gauge', homeDir: tree.abs('home'), now: () => new Date(2026, 9, 21, 15, 0) });
  try { return { data: await adapter.codexCredits(), calls }; } catch (error) { return { error, calls }; } finally { t.mock.restoreAll(); tree.cleanup(); }
}

test('codex-credits: the month limit is the one in the settings file', async (t) => {
  const { data, error } = await reading(t, '{"month_limit": 1200}');
  assert.equal(error, undefined);
  assert.equal(data.month_limit, 1200);
  assert.equal(data.usd_per_credit, 0.04);
  assert.ok(data.month.credits >= 21, 'the credits still read');
});

test('codex-credits: with no settings file there is no limit, and the credits still read', async (t) => {
  const { data, error } = await reading(t, undefined);
  assert.equal(error, undefined);
  assert.equal(data.month_limit, null);
  assert.ok(data.month.credits >= 21);
});

test('codex-credits: a settings file that cannot be used is named, and nothing is asked of the service', async (t) => {
  for (const text of ['', '{month_limit: 5}', 'null', '[]', '{}', '{"month_limit": "1200"}', '{"month_limit": 0}', '{"month_limit": -1}', '{"month_limit": 1e999}']) {
    const { error, calls } = await reading(t, text);
    assert.ok(error, text);
    assert.equal(error.code, 'codex_settings', text);
    assert.match(error.message, /~\/\.config\/conn\/codex-credits\.json must be JSON with month_limit as a number above 0/, 'the file is named, not turned into [path]');
    assert.deepEqual(calls, []);
  }
});

test('the code holds no limit of its own', () => {
  assert.equal(/MONTH_LIMIT\s*=\s*\d/.test(require('fs').readFileSync(path.join(__dirname, '..', 'adapter.js'), 'utf8')), false);
});
