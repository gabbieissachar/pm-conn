'use strict';

// node --test setup/transcript-reader/sendledger.test.js
// The ledger of forwarded Sends (sendledger.js): a retry of a message that landed types nothing, a retry that joins a Send under way waits for it, a Send nothing was typed for is forgotten,
// and one that may have been typed is never typed again by a retry. Files only under /tmp, no secret-looking file.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const { create, fingerprint, LedgerError } = require('./sendledger');

const tmp = () => fs.mkdtempSync(path.join('/tmp', 'sl-'));
const ID = 'send-0123456789abcdef';
const fp = (text = 'hello') => fingerprint(['sess', text, []]);
const refused = () => Object.assign(new Error('no pane'), { typed: 'no' });
const unknown = () => Object.assign(new Error('herdr did not answer'), { typed: 'maybe' });

test('a send that landed answers "already" to a retry with the time of the first, and types nothing again', async () => {
  const file = path.join(tmp(), 'ids.json');
  let typed = 0, clock = 1_800_000_000_000;
  const ledger = create({ file, now: () => clock });
  const first = await ledger.run(ID, fp(), async () => { typed += 1; return { label: 'alpha', herdr: 'work', status: 'idle' }; });
  assert.deepEqual(first, { label: 'alpha', herdr: 'work', status: 'idle' });
  clock += 60_000;
  const again = await ledger.run(ID, fp(), async () => { typed += 1; return {}; });
  assert.equal(typed, 1);
  assert.equal(again.already, true);
  assert.equal(again.label, 'alpha');
  assert.equal(again.at, 1_800_000_000, 'the time of the first');
});

test('a retry that arrives while the send is running joins it: one typing, one answer for both', async () => {
  const ledger = create({ file: path.join(tmp(), 'ids.json') });
  let typed = 0, release;
  const gate = new Promise((resolve) => { release = resolve; });
  const first = ledger.run(ID, fp(), async () => { typed += 1; await gate; return { label: 'alpha' }; });
  const second = ledger.run(ID, fp(), async () => { typed += 1; return { label: 'other' }; });
  release();
  const [a, b] = await Promise.all([first, second]);
  assert.equal(typed, 1);
  assert.equal(a.label, 'alpha');
  assert.equal(b.label, 'alpha');
  assert.equal(b.joined, true);
});

test('a send that was refused before the pane was touched is forgotten: the same id is a first try again', async () => {
  const ledger = create({ file: path.join(tmp(), 'ids.json') });
  await assert.rejects(ledger.run(ID, fp(), async () => { throw refused(); }), /no pane/);
  assert.equal(ledger.peek(ID), null);
  let typed = 0;
  const result = await ledger.run(ID, fp(), async () => { typed += 1; return { label: 'alpha' }; });
  assert.equal(typed, 1);
  assert.equal(result.already, undefined);
});

test('a send that may have been typed is never typed again by a retry: it says so, and a new id is the owner\'s choice', async () => {
  const ledger = create({ file: path.join(tmp(), 'ids.json') });
  await assert.rejects(ledger.run(ID, fp(), async () => { throw unknown(); }), /did not answer/);
  assert.equal(ledger.peek(ID).state, 'maybe');
  let typed = 0;
  await assert.rejects(ledger.run(ID, fp(), async () => { typed += 1; return {}; }), (error) => error instanceof LedgerError && error.code === 'maybe_sent' && error.status === 409 && /not known whether/.test(error.message));
  assert.equal(typed, 0);
  const fresh = await ledger.run('send-fedcba9876543210', fp(), async () => { typed += 1; return { label: 'alpha' }; });
  assert.equal(typed, 1);
  assert.equal(fresh.label, 'alpha');
});

test('an error that says nothing about what was typed counts as "may have been"', async () => {
  const ledger = create({ file: path.join(tmp(), 'ids.json') });
  await assert.rejects(ledger.run(ID, fp(), async () => { throw new Error('boom'); }), /boom/);
  assert.equal(ledger.peek(ID).state, 'maybe');
});

test('the id is on disk before the pane is touched: a node killed in the middle leaves "maybe", and a send that landed survives a restart', async () => {
  const file = path.join(tmp(), 'ids.json');
  const ledger = create({ file });
  let release;
  const gate = new Promise((resolve) => { release = resolve; });
  const running = ledger.run(ID, fp(), async () => { await gate; return { label: 'alpha' }; });
  const during = JSON.parse(fs.readFileSync(file, 'utf8'));
  assert.deepEqual(during.ids.map((x) => [x.id, x.state]), [[ID, 'maybe']]);
  // the node is killed here: a new one reads the file
  const restarted = create({ file });
  await assert.rejects(restarted.run(ID, fp(), async () => ({})), (error) => error.code === 'maybe_sent');
  release();
  await running;
  const done = create({ file });
  const again = await done.run(ID, fp(), async () => { throw new Error('must not run'); });
  assert.equal(again.already, true);
  assert.equal(again.label, 'alpha');
  assert.equal(fs.statSync(file).mode & 0o777, 0o600, 'owner-only');
});

test('an id used for another message is refused, and an id that is not one is too', async () => {
  const ledger = create({ file: path.join(tmp(), 'ids.json') });
  await ledger.run(ID, fp('first'), async () => ({ label: 'alpha' }));
  await assert.rejects(ledger.run(ID, fp('second'), async () => ({})), (error) => error.code === 'send_id_reused');
  for (const bad of ['', 'short', 'has space in it 0123456789', 'x'.repeat(65), 7, null, undefined, '../../etc/passwd0123']) {
    await assert.rejects(ledger.run(bad, fp(), async () => ({})), (error) => error.code === 'bad_send_id');
  }
});

test('it keeps the newest 500 ids of the last 7 days and no more', async () => {
  let clock = 1_800_000_000_000;
  const ledger = create({ file: path.join(tmp(), 'ids.json'), now: () => clock, max: 5, keepMs: 3 * 3600 * 1000 });
  for (let i = 0; i < 8; i += 1) { clock += 1000; await ledger.run(`send-${String(i).padStart(16, '0')}`, fp(String(i)), async () => ({})); }
  assert.equal(ledger.size(), 5);
  assert.equal(ledger.peek('send-0000000000000000'), null, 'the oldest went first');
  assert.ok(ledger.peek('send-0000000000000007'));
  clock += 4 * 3600 * 1000;
  await ledger.run('send-9999999999999999', fp('late'), async () => ({}));
  assert.equal(ledger.size(), 1, 'what is older than the keeping time went');
});

test('a ledger file that is damaged or from nothing is an empty ledger', () => {
  const dir = tmp();
  fs.writeFileSync(path.join(dir, 'a.json'), '{not json');
  fs.writeFileSync(path.join(dir, 'b.json'), JSON.stringify({ ids: [{ id: 'x', fp: 1 }, null, 7, { id: ID, fp: 'f', at: 5, state: 'sent', result: { label: 'a' } }] }));
  assert.equal(create({ file: path.join(dir, 'a.json') }).size(), 0);
  assert.equal(create({ file: path.join(dir, 'missing.json') }).size(), 0);
  assert.equal(create({ file: path.join(dir, 'b.json') }).size(), 1, 'only the well-formed entry');
});

test('a message typed and never seen in the agent\'s log stays unknown: this answer says so, and a retry types nothing and does not call it sent', async () => {
  const file = path.join(tmp(), 'ids.json');
  let typed = 0;
  const ledger = create({ file });
  const lost = await ledger.run(ID, fp(), async () => { typed += 1; return { label: 'alpha', delivery: { state: 'not_delivered', screen: ['a line'] } }; });
  assert.equal(lost.delivery.state, 'not_delivered');
  await assert.rejects(ledger.run(ID, fp(), async () => { typed += 1; return {}; }), { code: 'maybe_sent', status: 409 });
  await assert.rejects(create({ file }).run(ID, fp(), async () => { typed += 1; return {}; }), { code: 'maybe_sent' }, 'and after a restart of the node');
  assert.equal(typed, 1);
  assert.equal(fs.readFileSync(file, 'utf8').includes('a line'), false, 'no screen is kept in the ledger');
});

test('what the log said of a landed message is kept and told again, and nothing else of the delivery', async () => {
  const file = path.join(tmp(), 'ids.json');
  await create({ file }).run(ID, fp(), async () => ({ label: 'alpha', text: 'the words', delivery: { state: 'answered_dialog', screen: ['a line'] } }));
  const again = await create({ file }).run(ID, fp(), async () => { throw new Error('typed again'); });
  assert.deepEqual(again.delivery, { state: 'answered_dialog' });
  assert.equal(again.already, true);
  assert.equal(/the words|a line/.test(fs.readFileSync(file, 'utf8')), false);
});
