'use strict';

// Tests for who may connect to the phone listener of a shared machine (phonegate.js). Run from the repo root:
//   node --test setup/transcript-reader/phonegate.test.js
// Everything is in memory: the whois call is a function in the test, never a program on PATH, and no file, folder, socket or process is made here.

const test = require('node:test');
const assert = require('node:assert/strict');
const gate = require('./phonegate');

const OWNER = 'owner@example.invalid';
const OTHER = 'someone@example.invalid';
const ADDR = '100.101.102.103';

// What `tailscale whois --json` answers for a person's device.
const person = (login, extra = {}) => ({ Node: { ID: 1, Name: 'phone.example.invalid.', Addresses: [`${ADDR}/32`], ...extra }, UserProfile: { ID: 7, LoginName: login, DisplayName: 'A person' } });
const answers = (value) => async () => value;
const counting = (value) => { const fn = async () => { fn.calls += 1; return typeof value === 'function' ? value() : value; }; fn.calls = 0; return fn; };
const clock = (start = 1000) => { const c = () => c.t; c.t = start; return c; };
const OWN = ['127.0.0.1', '100.99.98.97', '192.168.1.20'];
const check = (overrides) => gate.decide({ addr: ADDR, owner: OWNER, own: OWN, whois: answers(person(OWNER)), ...overrides });

test('the owner\'s device is let in, and only it', async () => {
  const verdict = await check();
  assert.equal(verdict.allow, true);
  assert.equal(verdict.reason, 'owner');
  assert.equal((await check({ whois: answers(person(OTHER)) })).reason, 'other-user');
});

// The table: what whois says, and what the gate answers. A refusal never depends on the text of the answer being friendly.
const TABLE = [
  ['the owner', person(OWNER), true, 'owner'],
  ['the owner, written in another case', person('Owner@Example.Invalid'), true, 'owner'],
  ['the owner as a JSON text', JSON.stringify(person(OWNER)), true, 'owner'],
  ['the owner, in the fewest fields', { Node: { ID: 1 }, UserProfile: { LoginName: OWNER } }, true, 'owner'],
  ['another user', person(OTHER), false, 'other-user'],
  ['a login that only starts like the owner', person(`${OWNER}.evil`), false, 'other-user'],
  ['a login that only ends like the owner', person(`x${OWNER}`), false, 'other-user'],
  ['a tagged device', person(OWNER, { Tags: ['tag:server'] }), false, 'tagged-device'],
  ['the tagged-devices login', person('tagged-devices'), false, 'tagged-device'],
  ['a tag list that is empty is no tag', person(OWNER, { Tags: [] }), true, 'owner'],
  ['a null tag list is no tag', person(OWNER, { Tags: null }), true, 'owner'],
  ['an empty object', {}, false, 'bad-answer'],
  ['null', null, false, 'bad-answer'],
  ['a number', 42, false, 'bad-answer'],
  ['an array', [person(OWNER)], false, 'bad-answer'],
  ['text that is not JSON', 'not json', false, 'bad-answer'],
  ['empty text', '', false, 'bad-answer'],
  ['JSON text that is not an object', '"owner"', false, 'bad-answer'],
  ['no user profile', { Node: { ID: 1 } }, false, 'bad-answer'],
  ['no node', { UserProfile: { LoginName: OWNER } }, false, 'bad-answer'],
  ['no login', { Node: {}, UserProfile: {} }, false, 'bad-answer'],
  ['an empty login', person(''), false, 'bad-answer'],
  ['a login that is a number', person(7), false, 'bad-answer'],
  ['a login with a space in it', person(`${OWNER} x`), false, 'bad-answer'],
  ['a login with a newline in it', person(`${OWNER}\n`.replace(/\n$/, '\nx')), false, 'bad-answer'],
  ['tags that are not a list', person(OWNER, { Tags: 'tag:x' }), false, 'bad-answer'],
  ['a very long tag list', person(OWNER, { Tags: Array.from({ length: 1000 }, (_, i) => `tag:${i}`) }), false, 'bad-answer'],
  ['a very large answer as text', JSON.stringify(person(OWNER, { Padding: 'x'.repeat(gate.MAX_ANSWER_CHARS) })), false, 'too-large'],
  ['a very long login', person(`${'a'.repeat(300)}@example.invalid`), false, 'bad-answer'],
];
for (const [name, answer, allow, reason] of TABLE) {
  test(`whois says: ${name}`, async () => {
    const verdict = await check({ whois: answers(answer) });
    assert.equal(verdict.allow, allow);
    assert.equal(verdict.reason, reason);
  });
}

test('a whois that fails, throws or never answers refuses, and a failure is not kept', async () => {
  const rejects = await check({ whois: async () => { throw new Error('tailscale is not running'); } });
  assert.deepEqual([rejects.allow, rejects.reason], [false, 'whois-error']);
  const throws = await check({ whois: () => { throw new Error('no such program'); } });
  assert.deepEqual([throws.allow, throws.reason], [false, 'whois-error']);
  const started = Date.now();
  const slow = await check({ whois: () => new Promise(() => {}), timeoutMs: 30 });
  assert.deepEqual([slow.allow, slow.reason], [false, 'whois-timeout']);
  assert.ok(Date.now() - started < 1500, 'it gave up at the timeout');
  // The same caller is asked again after a failure, so one hiccup does not lock the owner out.
  const cache = gate.makeCache();
  let down = true;
  const whois = counting(() => { if (down) throw new Error('down'); return person(OWNER); });
  assert.equal((await check({ whois, cache })).allow, false);
  down = false;
  assert.equal((await check({ whois, cache })).allow, true);
  assert.equal(whois.calls, 2);
});

test('an answer that comes after the timeout does not let anyone in', async () => {
  const late = () => new Promise((resolve) => setTimeout(() => resolve(person(OWNER)), 80));
  const verdict = await check({ whois: late, timeoutMs: 20 });
  assert.equal(verdict.allow, false);
  await new Promise((resolve) => setTimeout(resolve, 120));
  assert.equal((await check({ whois: late, timeoutMs: 20 })).allow, false, 'the late answer was not kept as a verdict');
});

test('no owner setting means nobody is let in, and whois is not even asked', async () => {
  for (const owner of [undefined, null, '', '   ', 42, {}, 'two words', 'a\nb', `${'a'.repeat(300)}@example.invalid`]) {
    const whois = counting(person(OWNER));
    const verdict = await check({ owner, whois });
    assert.deepEqual([verdict.allow, verdict.reason], [false, 'owner-not-set'], `owner ${JSON.stringify(owner)}`);
    assert.equal(whois.calls, 0);
  }
});

test('no whois function means nobody is let in', async () => {
  for (const whois of [undefined, null, 'tailscale', {}]) {
    const verdict = await check({ whois });
    assert.deepEqual([verdict.allow, verdict.reason], [false, 'no-whois']);
  }
});

test('an address that is not a Tailscale address is refused without asking whois', async () => {
  const bad = [
    undefined, null, '', 42, {}, [ADDR],
    '127.0.0.1', '0.0.0.0', '10.0.0.1', '192.168.1.5', '172.16.0.1', '8.8.8.8', '169.254.1.1',
    '100.63.255.255', '100.128.0.0', '100.200.1.1', '99.64.0.1',
    '100.101.102', '100.101.102.103.104', '100.101.102.256', '100.101.102.01', '100.101.102.', ' 100.101.102.103', '100.101.102.103 ', '100.101.102.103\n', '100.101.102.103:8768', '[100.101.102.103]',
    '100.101.102.103/32', '100.101.102.103;ls', '-100.101.102.103', '--json', '0x64.0x65.0x66.0x67',
    '::1', 'fe80::1', '::ffff:127.0.0.1', '::ffff:100.101.102.103', '::FFFF:100.101.102.103', 'fd7a:115c:a1e0::1', 'FD7A:115C:A1E0:AB12::7', 'fd7a:115c:a1e0:0:0:0:0:1', '[fd7a:115c:a1e0::1]',
    'x'.repeat(100),
  ];
  for (const addr of bad) {
    const whois = counting(person(OWNER));
    const verdict = await check({ addr, whois });
    assert.deepEqual([verdict.allow, verdict.reason], [false, 'bad-address'], `address ${JSON.stringify(addr)}`);
    assert.equal(whois.calls, 0, `whois was not asked about ${JSON.stringify(addr)}`);
  }
});

test('a Tailscale IPv4 address is accepted at both ends of its range, and whois gets it as written', async () => {
  const seen = [];
  const whois = async (addr) => { seen.push(addr); return { Node: { ID: 1 }, UserProfile: { LoginName: OWNER } }; };
  for (const addr of ['100.64.0.0', '100.127.255.255', '100.101.102.103']) {
    assert.equal((await check({ addr, whois, cache: gate.makeCache() })).allow, true, addr);
  }
  assert.deepEqual(seen, ['100.64.0.0', '100.127.255.255', '100.101.102.103']);
});

test('a verdict is kept for a few seconds and then asked again: a device that left the tailnet loses its way in', async () => {
  const cache = gate.makeCache();
  const now = clock();
  let login = OWNER;
  const whois = counting(() => person(login));
  const run = () => check({ whois, cache, now, ttlMs: 5000 });
  assert.equal((await run()).allow, true);
  login = OTHER;
  now.t += 4999;
  const kept = await run();
  assert.equal(kept.allow, true, 'still the kept verdict');
  assert.equal(kept.cached, true);
  assert.equal(whois.calls, 1);
  now.t += 2;
  const after = await run();
  assert.deepEqual([after.allow, after.reason], [false, 'other-user']);
  assert.equal(whois.calls, 2);
});

test('a refusal because of another user is kept as well, and a changed owner setting meets no old verdict', async () => {
  const cache = gate.makeCache();
  const now = clock();
  const whois = counting(person(OWNER));
  assert.equal((await check({ owner: OTHER, whois, cache, now })).allow, false);
  assert.equal((await check({ owner: OTHER, whois, cache, now })).allow, false);
  assert.equal(whois.calls, 1);
  assert.equal((await check({ owner: OWNER, whois, cache, now })).allow, true, 'the owner is asked afresh');
  assert.equal(whois.calls, 2);
});

test('the kept time is capped, and 0 keeps nothing', async () => {
  const cache = gate.makeCache();
  const now = clock();
  const whois = counting(person(OWNER));
  await check({ whois, cache, now, ttlMs: 10 * 60 * 1000 });
  now.t += gate.MAX_TTL_MS + 1;
  await check({ whois, cache, now, ttlMs: 10 * 60 * 1000 });
  assert.equal(whois.calls, 2, 'a ten minute setting is held to one minute');
  const none = counting(person(OWNER));
  await check({ whois: none, cache: gate.makeCache(), now, ttlMs: 0 });
  await check({ whois: none, cache: gate.makeCache(), now, ttlMs: 0 });
  assert.equal(none.calls, 2);
  const same = gate.makeCache();
  await check({ whois: none, cache: same, now, ttlMs: 0 });
  await check({ whois: none, cache: same, now, ttlMs: 0 });
  assert.equal(none.calls, 4, 'with 0 nothing is kept in a shared cache either');
});

test('the cache stays small however many addresses call', async () => {
  const cache = gate.makeCache();
  const wide = counting({ Node: { ID: 1 }, UserProfile: { LoginName: OWNER } });
  for (let i = 0; i < 600; i += 1) await check({ addr: `100.100.${Math.floor(i / 250)}.${i % 250}`, whois: wide, cache });
  assert.ok(cache.entries.size <= 256, `kept ${cache.entries.size} verdicts`);
});

test('a verdict is a plain copy: changing it does not change the next answer', async () => {
  const cache = gate.makeCache();
  const first = await check({ cache });
  first.allow = false;
  const second = await check({ cache });
  assert.equal(second.allow, true);
  second.allow = false;
  assert.equal((await check({ cache })).allow, true);
});

// A fake request and response for protect().
const fakeRes = () => { const res = { statusCode: 200, headers: {}, body: '', ended: false, setHeader(k, v) { res.headers[k.toLowerCase()] = v; }, end(text) { res.body += text || ''; res.ended = true; } }; return res; };
const fakeReq = (remoteAddress) => ({ socket: { remoteAddress } });

test('a refused caller sees no passcode page, no sign-in link and no reason; the handler never runs', async () => {
  const lines = [];
  const g = gate.createGate({ own: OWN, owner: OWNER, whois: answers(person(OTHER)), log: (line) => lines.push(line) });
  let ran = 0;
  const passcodePage = g.protect((req, res) => { ran += 1; res.end('<form action="/transcript-reader/signin">Passcode</form>'); });
  for (const remote of [ADDR, '127.0.0.1', undefined, '::ffff:100.101.102.103']) {
    const res = fakeRes();
    await passcodePage(fakeReq(remote), res);
    assert.equal(res.statusCode, 403);
    assert.equal(res.body, gate.REFUSAL_BODY);
    assert.ok(!/passcode|sign|form|owner|example/i.test(res.body + JSON.stringify(res.headers)), 'nothing in the answer tells what is behind it');
    assert.equal(res.headers['cache-control'], 'no-store');
  }
  assert.equal(await passcodePage({}, fakeRes()), undefined, 'a request with no socket');
  assert.equal(await passcodePage(undefined, fakeRes()), undefined, 'no request at all');
  assert.equal(ran, 0);
  assert.ok(lines.length >= 4, 'each refusal is logged');
  assert.ok(lines.every((line) => !line.includes(OTHER) && !line.includes(OWNER)), 'the log names a reason, never a login');
});

test('an allowed caller reaches the handler, with the rest of the arguments', async () => {
  const g = gate.createGate({ own: OWN, owner: OWNER, whois: answers(person(OWNER)) });
  const got = [];
  const handler = g.protect((req, res, extra) => { got.push(extra); res.end('page'); return 'done'; });
  const res = fakeRes();
  assert.equal(await handler(fakeReq(ADDR), res, 'more'), 'done');
  assert.equal(res.body, 'page');
  assert.equal(res.statusCode, 200);
  assert.deepEqual(got, ['more']);
});

test('a log that throws, or a whois that throws, still refuses', async () => {
  const g = gate.createGate({ own: OWN, owner: OWNER, whois: () => { throw new Error('boom'); }, log: () => { throw new Error('log is full'); } });
  const res = fakeRes();
  let ran = false;
  await g.protect(() => { ran = true; })(fakeReq(ADDR), res);
  assert.equal(res.statusCode, 403);
  assert.equal(ran, false);
});

test('this machine\'s own address is refused, whatever whois would say: on a shared machine any account can connect from it', async () => {
  const whois = counting(person(OWNER));
  const verdict = await check({ addr: '100.99.98.97', whois });
  assert.deepEqual([verdict.allow, verdict.reason], [false, 'own-address']);
  assert.equal(whois.calls, 0);
  assert.equal((await check({ own: () => [ADDR] })).reason, 'own-address', 'asked at every call');
});

test('with no list of this machine\'s addresses nobody is let in', async () => {
  for (const own of [undefined, null, '100.99.98.97', {}, () => undefined, () => { throw new Error('no interfaces'); }]) {
    const whois = counting(person(OWNER));
    const verdict = await check({ own, whois });
    assert.deepEqual([verdict.allow, verdict.reason], [false, 'own-unknown']);
    assert.equal(whois.calls, 0);
  }
});

test('a connection whose two ends are the same address is refused, even when the list does not name it', async () => {
  const lines = [];
  const g = gate.createGate({ own: [], owner: OWNER, whois: answers(person(OWNER)), log: (line) => lines.push(line) });
  let ran = 0;
  const res = fakeRes();
  await g.protect(() => { ran += 1; })({ socket: { remoteAddress: ADDR, localAddress: ADDR } }, res);
  assert.equal(res.statusCode, 403);
  assert.equal(ran, 0);
  assert.deepEqual(lines, [`phone gate refused: own-address from ${ADDR}`]);
});

test('an owner given as a function is asked at every call, so switching off shuts a running gate at once', async () => {
  let owner = OWNER;
  const g = gate.createGate({ own: OWN, owner: () => owner, whois: answers(person(OWNER)) });
  assert.equal((await g.decide(ADDR)).allow, true);
  owner = null;
  assert.deepEqual([(await g.decide(ADDR)).allow, (await g.decide(ADDR)).reason], [false, 'owner-not-set']);
  const broken = gate.createGate({ own: OWN, owner: () => { throw new Error('unreadable'); }, whois: answers(person(OWNER)) });
  assert.equal((await broken.decide(ADDR)).allow, false);
});

// A whois that answers when the test says so.
const held = () => {
  const waiting = [];
  const whois = () => new Promise((resolve) => waiting.push(resolve));
  return { whois, waiting, answer: (value) => { for (const resolve of waiting.splice(0)) resolve(value); } };
};

test('requests that arrive together share one lookup', async () => {
  const slow = held();
  const cache = gate.makeCache();
  const asked = Array.from({ length: 50 }, () => check({ whois: slow.whois, cache }));
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal(slow.waiting.length, 1);
  slow.answer(person(OWNER));
  assert.deepEqual([...new Set((await Promise.all(asked)).map((verdict) => verdict.reason))], ['owner']);
});

test('only so many lookups run at once, and a slot is free again only when its whois is over', async () => {
  const slow = held();
  const cache = gate.makeCache();
  const from = (n) => check({ addr: `100.64.0.${n}`, whois: slow.whois, cache, timeoutMs: 5 });
  const first = await Promise.all(Array.from({ length: 8 }, (_, i) => from(i + 1)));
  assert.deepEqual([...new Set(first.map((verdict) => verdict.reason))], ['whois-timeout']);
  // the gate has given up, but the eight processes are still there
  assert.equal((await from(9)).reason, 'busy');
  assert.equal(slow.waiting.length, 8);
  slow.answer(person(OWNER));
  await new Promise((resolve) => setImmediate(resolve));
  const after = from(9);
  await new Promise((resolve) => setImmediate(resolve));
  slow.answer(person(OWNER));
  assert.equal((await after).reason, 'owner');
});
