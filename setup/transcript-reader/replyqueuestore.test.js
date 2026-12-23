'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { create, ReplyQueueError, KEEP_MS } = require('./replyqueuestore');

const CONV = '11111111-1111-4111-8111-111111111111';
const OLD = '22222222-2222-4222-8222-222222222222';
const key = n => `abcdef12-3456-4789-8abc-${String(n).padStart(12, '0')}:reply`;

function fixture() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'reader-reply-queue-'));
  const file = path.join(dir, 'out', 'reply-queue.json');
  let clock = 1_800_000_000_000;
  const store = create({ file, now: () => clock });
  return { dir, file, store, now: () => clock, advance: ms => { clock += ms; }, close: () => fs.rmSync(dir, { recursive: true, force: true }) };
}

test('shared queue is owner-only, atomic, revisioned, and stores reply ids and times but no text', () => {
  const f = fixture();
  try {
    assert.deepEqual(f.store.read(), { rev: 0, queues: [] });
    const added = f.store.change({ op: 'add', conv: CONV, ids: [CONV], key: key(1), at: 100, queued: f.now() });
    assert.equal(added.rev, 1);
    assert.equal(fs.statSync(f.file).mode & 0o777, 0o600);
    assert.equal(fs.statSync(path.dirname(f.file)).mode & 0o777, 0o700);
    assert.deepEqual(added.queues[0].items, [{ key: key(1), at: 100, queued: f.now() }]);
    assert.equal(JSON.stringify(added).includes('reply text'), false);
    assert.deepEqual(Object.keys(JSON.parse(fs.readFileSync(f.file, 'utf8')).queues[0].items[0]).sort(), ['at', 'key', 'queued']);
    assert.equal(f.store.change({ op: 'add', conv: CONV, ids: [CONV], key: key(1), at: 100, queued: f.now() }).rev, 1, 'adding twice is a no-op');
  } finally { f.close(); }
});

test('done, clear and restore are shared operations, and /clear ids move the queue to the newest conversation id', () => {
  const f = fixture();
  try {
    f.store.change({ op: 'add', conv: OLD, ids: [OLD], key: key(1), at: 100, queued: f.now() });
    const moved = f.store.change({ op: 'add', conv: CONV, ids: [OLD, CONV], key: key(2), at: 200, queued: f.now() });
    assert.deepEqual(moved.queues.map(q => q.conv), [CONV]);
    assert.deepEqual(moved.queues[0].items.map(item => item.key), [key(1), key(2)]);
    const done = f.store.change({ op: 'remove', conv: CONV, ids: [OLD, CONV], key: key(1) });
    assert.deepEqual(done.removed, { key: key(1), at: 100, queued: f.now() });
    const cleared = f.store.change({ op: 'clear', conv: CONV, ids: [OLD, CONV] });
    assert.deepEqual(cleared.cleared.map(item => item.key), [key(2)]);
    assert.deepEqual(f.store.change({ op: 'restore', conv: CONV, ids: [CONV], items: cleared.cleared }).queues[0].items.map(item => item.key), [key(2)]);
  } finally { f.close(); }
});

test('expiry, reply cap and conversation cap follow the queue rules', () => {
  const f = fixture();
  try {
    f.store.change({ op: 'add', conv: CONV, ids: [CONV], key: key(1), at: 1, queued: f.now() });
    f.advance(KEEP_MS);
    assert.deepEqual(f.store.read(), { rev: 2, queues: [] });
    const small = create({ file: path.join(f.dir, 'small.json'), now: f.now, maxItems: 2, maxConversations: 2 });
    small.change({ op: 'add', conv: CONV, key: key(1), at: 1, queued: f.now() });
    small.change({ op: 'add', conv: CONV, key: key(2), at: 2, queued: f.now() });
    assert.throws(() => small.change({ op: 'add', conv: CONV, key: key(3), at: 3, queued: f.now() }), (error) => error instanceof ReplyQueueError && error.status === 409 && error.code === 'too_many');
    small.change({ op: 'add', conv: OLD, key: key(4), at: 4, queued: f.now() });
    small.change({ op: 'add', conv: '33333333-3333-4333-8333-333333333333', key: key(5), at: 5, queued: f.now() });
    assert.equal(small.read().queues.length, 2);
  } finally { f.close(); }
});

test('a malformed file is not overwritten until the first valid write, and the original is kept aside', () => {
  const f = fixture();
  try {
    fs.mkdirSync(path.dirname(f.file), { recursive: true });
    fs.writeFileSync(f.file, '{"not":"a queue"}');
    assert.deepEqual(f.store.read(), { rev: 0, queues: [] });
    f.store.change({ op: 'add', conv: CONV, key: key(1), at: 1, queued: f.now() });
    assert.equal(fs.readFileSync(f.file + '.unreadable', 'utf8'), '{"not":"a queue"}');
  } finally { f.close(); }
});
