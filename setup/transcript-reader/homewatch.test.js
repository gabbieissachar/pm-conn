'use strict';

// A write of a Firstmate file the last build named (out/home-watch.json, supervision.Homes.watch_list) starts another build, as a write of a listed log
// does: the session chip's percentage and roll-overs change with no log changing. Made-up folders, a stand-in for Herdr and for reader.py.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const http = require('http');
const os = require('os');
const path = require('path');
const { create, TOKEN_HEADER } = require('./api');

const SESSION = 'aaaaaaaa-1111-4111-8111-111111111111';

// A reader whose page was built at `built` (seconds), with one listed log and one home's gauge record, both written before it.
async function start(t, options = {}) {
  const base = fs.mkdtempSync(path.join(os.tmpdir(), 'home-watch-'));
  const root = path.join(base, 'repo');
  const outDir = path.join(root, 'setup', 'transcript-reader', 'out');
  const projectsDir = path.join(base, 'projects');
  const state = path.join(base, 'home', 'state');
  for (const folder of [outDir, path.join(projectsDir, '-Users-someone-home'), path.join(state, 'ctx'), path.join(state, 'rollover'), path.join(base, 'codex')]) fs.mkdirSync(folder, { recursive: true });
  const built = Math.floor(Date.now() / 1000) - 100;
  const written = (file, text, at) => { fs.writeFileSync(file, text); fs.utimesSync(file, at, at); };
  const record = path.join(state, 'ctx', `${SESSION}.json`);
  const audit = path.join(state, 'rollover', 'audit.log');  // no roll yet
  written(path.join(outDir, 'sessions.txt'), `${SESSION}\n`, built);
  written(path.join(outDir, 'prototype.stamp'), String(built), built);
  written(path.join(projectsDir, '-Users-someone-home', `${SESSION}.jsonl`), '{}\n', built - 10);
  written(record, '{}\n', built - 10);
  written(path.join(outDir, 'home-watch.json'), JSON.stringify({ version: 1, files: [record, audit, 'not/absolute'] }), built);
  const builds = [];
  const ok = (stdout) => ({ code: 0, stdout, stderr: '', timedOut: false, truncated: false });
  let clock = Date.now();
  const config = path.join(base, 'config');
  let api;
  const server = http.createServer((req, res) => { if (!api.handle(req, res)) { res.writeHead(404); res.end(); } });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const port = server.address().port;
  api = create({
    root, outDir, port, projectsDir, claudeSessionsDir: path.join(base, 'sessions'), codexSessionsDir: path.join(base, 'codex'), copilotHomeDir: path.join(base, 'copilot'),
    pinsFile: path.join(config, 'pins.json'), starsFile: path.join(config, 'stars.json'), sheetFlagsFile: path.join(config, 'sheet-flags.json'), hiddenFile: path.join(config, 'hidden.json'),
    runner: async (file, args) => { if (file === 'python3') { builds.push(args[2]); return ok(''); } return ok(JSON.stringify({ sessions: [] })); },
    now: () => clock, rebuildEveryMs: 0, log: () => {}, ...options,
  });
  t.after(async () => { api.close(); await new Promise((resolve) => server.close(resolve)); fs.rmSync(base, { recursive: true, force: true }); });
  // One state poll of a page, a second after the last, with whatever build it starts run to its end.
  const poll = async () => {
    clock += 1000;
    const status = await new Promise((resolve, reject) => http.get({ host: '127.0.0.1', port, path: '/api/transcript-reader/state', agent: false, headers: { Host: `localhost:${port}`, [TOKEN_HEADER]: api.guard.token } },
      (res) => { res.resume(); res.on('end', () => resolve(res.statusCode)); }).on('error', reject));
    assert.equal(status, 200);
    await new Promise((resolve) => setImmediate(resolve));
    return builds.length;
  };
  const stampAgain = () => written(path.join(outDir, 'prototype.stamp'), String(built), Date.now() / 1000);  // the same build, as a build ends
  const name = (...files) => written(path.join(outDir, 'home-watch.json'), JSON.stringify({ version: 1, files }), Date.now() / 1000);
  return { state, record, audit, built, written, builds, poll, name, stampAgain };
}

test('a gauge record or an audit line written after the build starts one more build, and only one', async (t) => {
  const lab = await start(t);
  assert.equal(await lab.poll(), 0, 'nothing was written since the page was built');
  lab.written(lab.record, '{"percent":73}\n', lab.built + 5);  // the status line, after the reply was already read
  assert.equal(await lab.poll(), 1);
  assert.equal(await lab.poll(), 1, 'one build for one write');
  lab.written(lab.audit, 'outcome=restarted\n', lab.built + 9);  // the roll's line, appended after its successor check
  assert.equal(await lab.poll(), 2);
  assert.deepEqual(lab.builds, ['rebuild', 'rebuild']);
});

test('the folders of the named files are watched, so the build starts with no poll', async (t) => {
  const lab = await start(t, { watch: true, sweepMs: 60_000 });
  await lab.poll();
  await new Promise((resolve) => setTimeout(resolve, 300));  // the watchers are in place
  assert.equal(lab.builds.length, 0);
  lab.written(lab.record, '{"percent":73}\n', lab.built + 5);
  for (let i = 0; i < 100 && !lab.builds.length; i++) await new Promise((resolve) => setTimeout(resolve, 100));
  assert.deepEqual(lab.builds, ['rebuild']);
});

test('a file a later build names in a folder already watched is noticed there too', async (t) => {
  const lab = await start(t, { watch: true, sweepMs: 60_000 });
  await lab.poll();
  await new Promise((resolve) => setTimeout(resolve, 300));
  const other = path.join(lab.state, 'ctx', 'bbbbbbbb-2222-4222-8222-222222222222.json');  // a session listed since: same home, same folder
  lab.name(lab.record, lab.audit, other);
  lab.stampAgain();
  await new Promise((resolve) => setTimeout(resolve, 500));  // the server looks again at what it watches
  assert.equal(lab.builds.length, 0);
  lab.written(other, '{"percent":12}\n', lab.built + 5);
  for (let i = 0; i < 50 && !lab.builds.length; i++) await new Promise((resolve) => setTimeout(resolve, 100));
  assert.deepEqual(lab.builds, ['rebuild']);
});
