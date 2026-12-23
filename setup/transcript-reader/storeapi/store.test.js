'use strict';
// The store reader against a made-up store: a session pulled from another machine is read, marked and searched like any other, and counts no open ask here.
// Binds nothing. Run: node --test storeapi/store.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { execFileSync } = require('node:child_process');
const { StoreReader } = require('./store.js');

const FAR = 'fa400001-0000-4000-8000-000000000001';

function lab() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'conn-storeapi-'));
  const run = (...args) => JSON.parse(execFileSync('python3', [path.join(__dirname, 'lab_store.py'), args[0], dir, ...args.slice(1)], { encoding: 'utf8', env: { PATH: process.env.PATH, HOME: dir, PYTHONDONTWRITEBYTECODE: '1' } }));
  const ids = run('make').ids;
  const folder = path.join(dir, 'store', 'peer-logs', 'sigma', '.claude', 'projects', '-work-far');
  fs.mkdirSync(folder, { recursive: true });
  const at = (n) => new Date(Date.now() - 60000 + n * 1000).toISOString();
  const record = (n, type, content) => ({ type, uuid: 'far-' + n, timestamp: at(n), sessionId: FAR, cwd: '/work/far', message: { role: type, content, ...(type === 'assistant' ? { id: 'm' + n, stop_reason: 'end_turn' } : {}) } });
  const lines = [record(0, 'user', 'Where does the heron nest?'), record(1, 'assistant', [{ type: 'text', text: 'Near the water. Which pond do you want?' }])];
  fs.writeFileSync(path.join(folder, FAR + '.jsonl'), lines.map((line) => JSON.stringify(line) + '\n').join(''));
  run('scan');
  return { ids, store: new StoreReader({ dir: path.join(dir, 'store') }) };
}

test('a session from another machine is listed, read and searched, and says which machine', () => {
  const { ids, store } = lab();
  try {
    const listed = store.sessions({ limit: 50 });
    assert.equal(listed.find((row) => row.session_id === FAR).machine, 'sigma');
    assert.equal(listed.find((row) => row.session_id === ids.alpha).machine, 'local');
    assert.equal(store.session(FAR).machine, 'sigma');
    assert.ok(store.counters().some((row) => row.session_id === FAR));
    const turns = store.turns(FAR);
    assert.equal(turns.length, 1);
    assert.equal(turns[0].input, 'Where does the heron nest?');
    assert.equal(store.turnAt(FAR, turns[0].idx).reply, turns[0].reply);
    assert.equal(store.marks(FAR).total, 1);
    assert.deepEqual(store.search('heron').map((hit) => [hit.session_id, hit.machine]), [[FAR, 'sigma']]);
    assert.equal(store.search('reader')[0].machine, 'local');
  } finally { store.close(); }
});

test('a session from another machine counts no open ask here', () => {
  const { store } = lab();
  try {
    assert.deepEqual(store.openAsks(FAR), []);
    assert.deepEqual(store.askCandidates([FAR]), []);
  } finally { store.close(); }
});
