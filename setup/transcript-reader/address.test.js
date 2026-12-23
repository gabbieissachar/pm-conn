'use strict';

// Tests for the reader page's address (prototype/address.js). Run from the repo root:
//   node --test setup/transcript-reader/address.test.js
// The file runs in a bare sandbox: the functions take a hash or a list of turns and answer plain values.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const address = vm.runInNewContext(fs.readFileSync(path.join(__dirname, 'prototype', 'address.js'), 'utf8') + '\naddress', { String, Array, URL });
const SID = '9322c689-5f92-495b-b073-26102bcd7137';
const UID = '5e6f7a8b-9c0d-4e1f-8a2b-3c4d5e6f7a8b';

test('#s= alone, and #s= with &d=, read as they always have', () => {
  assert.deepEqual({ ...address.parse('#s=9322c689') }, { session: '9322c689', doc: null, message: null });
  assert.deepEqual({ ...address.parse(`#s=${SID}`) }, { session: SID, doc: null, message: null });
  assert.deepEqual({ ...address.parse('#s=9322c689&d=0123456789') }, { session: '9322c689', doc: '0123456789', message: null });
});

test('&m= names a message: a uuid, a prefix of one, and the hashed id a turn without one gets', () => {
  assert.deepEqual({ ...address.parse(`#s=9322c689&m=${UID}`) }, { session: '9322c689', doc: null, message: UID });
  assert.equal(address.parse('#s=9322c689&m=5e6f7a8b-9c0d').message, '5e6f7a8b-9c0d');
  assert.equal(address.parse('#s=9322c689&m=5e6f7a').message, '5e6f7a');
  assert.equal(address.parse('#s=9322c689&m=t0123456789abcdef01234567').message, 't0123456789abcdef01234567');
});

test('anything else is not an address, so the page reads none', () => {
  for (const hash of ['', '#', '#s=', '#s=XYZ', '#m=5e6f7a8b-9c0d', '#s=9322c689&m=', '#s=9322c689&m=abc', '#s=9322c689&m=' + 'a'.repeat(65),
    '#s=9322c689&m=5e6f7a8b-9c0d&d=0123456789', '#s=9322c689&d=0123456789&m=5e6f7a8b-9c0d', '#s=9322c689&d=012345678',
    '#s=9322c689&x=1', '#s=9322c689&m=5e6f7a8b 9c0d', 'x#s=9322c689', '#s=9322c689&m=5e6f7a8b-9c0d&m=5e6f7a8b-9c0d']) {
    assert.equal(address.parse(hash), null, JSON.stringify(hash));
  }
  assert.equal(address.parse(undefined), null);
  assert.equal(address.parse(null), null);
});

test('a hash naming a document and a message together is not an address (the two are different places)', () => {
  assert.equal(address.parse('#s=9322c689&d=0123456789&m=5e6f7a8b-9c0d'), null);
});

test('build writes what parse reads, the session cut to 8 characters', () => {
  assert.equal(address.build({ session: SID }), '#s=9322c689');
  assert.equal(address.build({ session: SID, doc: '0123456789' }), '#s=9322c689&d=0123456789');
  assert.equal(address.build({ session: SID, message: UID }), `#s=9322c689&m=${UID}`);
  for (const parts of [{ session: SID }, { session: SID, doc: '0123456789' }, { session: SID, message: UID }]) {
    const back = address.parse(address.build(parts));
    assert.equal(back.session, SID.slice(0, 8));
    assert.equal(back.doc, parts.doc || null);
    assert.equal(back.message, parts.message || null);
  }
});

test('find answers the turn whose id is the given one, exactly or by its first characters', () => {
  const turns = [{ uid: 'aaaaaaaa-0000' }, { uid: UID }, { uid: '5e6f7a8b-ffff-4e1f-8a2b-3c4d5e6f7a8b' }, { uid: 'bbbbbbbb-1111' }];
  assert.equal(address.find(turns, UID), 1);
  assert.equal(address.find(turns, 'bbbbbbbb-1111'), 3);
  assert.equal(address.find(turns, 'bbbbbb'), 3);
  assert.equal(address.find(turns, '5e6f7a8b-9c0d'), 1);
});

test('find takes the exact id over an earlier turn whose id merely starts with it, and the first of two that share a start', () => {
  const turns = [{ uid: 'abcdef-longer' }, { uid: 'abcdef' }];
  assert.equal(address.find(turns, 'abcdef'), 1);
  assert.equal(address.find(turns, 'abcdef-'), 0);
  assert.equal(address.find([{ uid: '5e6f7a8b-1' }, { uid: '5e6f7a8b-2' }], '5e6f7a8b'), 0);
});

test('find answers -1 for an id no turn has, a turn without an id, and bad input', () => {
  assert.equal(address.find([{ uid: UID }], 'ffffffff-0000'), -1);
  assert.equal(address.find([{ source: 'session' }, null, { uid: 7 }], '5e6f7a'), -1);
  assert.equal(address.find([{ uid: UID }], ''), -1);
  assert.equal(address.find(null, UID), -1);
  assert.equal(address.find(undefined, UID), -1);
  assert.equal(address.find([{ uid: UID }], undefined), -1);
});

test('the part an address points at is the reply, or the message when the turn has no reply', () => {
  assert.equal(address.part({ reply: 'Here it is.' }), 'reply');
  assert.equal(address.part({ reply: '' }), 'in');
  assert.equal(address.part({}), 'in');
  assert.equal(address.part(null), 'in');
});

// ---------------------------------------------------------------- fromLink: a link in a reply that names this reader's own page

const PAGE = '/setup/transcript-reader/out/prototype.html';
const HERE = `https://laptop4work.tail1a2b3c.ts.net:8443${PAGE}#s=9322c689`;

test('fromLink: the reader\'s own address in any of its forms gives the hash to switch to', () => {
  for (const origin of ['https://laptop4work.tail1a2b3c.ts.net:8443', 'http://100.88.77.50:8768', 'http://localhost:8768', 'http://127.0.0.1:8768', 'http://[::1]:8768', 'https://laptop4work.tail1a2b3c.ts.net']) {
    assert.equal(address.fromLink(`${origin}${PAGE}#s=${SID}`, HERE), `#s=${SID}`, origin);
    assert.equal(address.fromLink(`${origin}${PAGE}#s=${SID}&m=${UID}`, HERE), `#s=${SID}&m=${UID}`, origin);
    assert.equal(address.fromLink(`${origin}${PAGE}#s=9322c689&d=0123456789`, HERE), '#s=9322c689&d=0123456789', origin);
  }
  assert.equal(address.fromLink(`HTTPS://LAPTOP4WORK.TAIL1A2B3C.TS.NET:8443${PAGE}#s=9322c689`, HERE), '#s=9322c689');
});

test('fromLink: what is not the reader\'s page on a reader host with an address is a link like any other', () => {
  const none = [
    `https://example.com${PAGE}#s=9322c689`,                                // another site with the same path
    `https://evil.ts.net.example.com${PAGE}#s=9322c689`,                    // a name that only ends like a Tailscale one
    `http://100.128.0.1:8768${PAGE}#s=9322c689`, `http://100.63.255.1:8768${PAGE}#s=9322c689`, `http://100.88.77.300:8768${PAGE}#s=9322c689`, `http://192.168.1.4:8768${PAGE}#s=9322c689`,
    `https://user:pass@localhost:8443${PAGE}#s=9322c689`, `https://localhost:8443${PAGE}?watch=1#s=9322c689`,
    'https://localhost:8443/setup/transcript-reader/out/live/index.html#s=9322c689', 'https://localhost:8443/setup/transcript-reader/board/#s=9322c689', `https://localhost:8443${PAGE}.evil#s=9322c689`,
    `https://localhost:8443${PAGE}`, `https://localhost:8443${PAGE}#`, `https://localhost:8443${PAGE}#s=XYZ`, `https://localhost:8443${PAGE}#s=9322c689&m=5e6f7a8b-9c0d&d=0123456789`,
    `ftp://localhost${PAGE}#s=9322c689`, `javascript:void(0)//localhost${PAGE}#s=9322c689`, 'mailto:x@localhost', '', undefined, null,
  ];
  for (const href of none) assert.equal(address.fromLink(href, HERE), null, String(href));
  // A relative link resolves against the page it is on: the reader's own page and a hash is an address, anywhere else is not.
  assert.equal(address.fromLink(`${PAGE}#s=9322c689`, HERE), '#s=9322c689');
  assert.equal(address.fromLink('#s=9322c689', HERE), '#s=9322c689', 'a link to a hash of this very page (the page itself only takes absolute http(s) links, so a session reference keeps its own handling)');
  assert.equal(address.fromLink('../live/index.html#s=9322c689', HERE), null);
  assert.equal(address.fromLink(`${PAGE}#s=9322c689`, 'https://example.com/x'), null, 'a page on another host, whatever its link says');
});

test('fromLink: the lite page\'s own path is switched to on the lite page only', () => {
  const lite = '/setup/transcript-reader/out/live/index.html', hash = `#s=${SID}&m=${UID}`;
  const onLite = `http://127.0.0.1:8768${lite}#s=9322c689`;
  assert.equal(address.fromLink(`http://localhost:8768${lite}${hash}`, onLite), hash, 'the local address message_link.py writes for another machine');
  assert.equal(address.fromLink(`https://machine.example.ts.net:8443${PAGE}${hash}`, onLite), hash, 'the tailnet address it writes beside it');
  for (const href of [`https://example.com${lite}${hash}`, `http://localhost:8768${lite}?watch=1${hash}`, `http://user@localhost:8768${lite}${hash}`, `ftp://localhost${lite}${hash}`, `http://localhost:8768${lite}`]) {
    assert.equal(address.fromLink(href, onLite), null, href);
  }
  assert.equal(address.fromLink(`http://localhost:8768${lite}${hash}`, `http://localhost:8768${PAGE}`), null, 'the full page lists no other machine');
});

test('readerHost: loopback, Tailscale addresses (100.64.0.0/10) and *.ts.net names, nothing else', () => {
  for (const host of ['localhost', 'LOCALHOST', '127.0.0.1', '[::1]', '100.64.0.0', '100.88.77.50', '100.127.255.255', 'a.ts.net', 'laptop4work.tail1a2b3c.ts.net']) assert.equal(address.readerHost(host), true, host);
  for (const host of ['', undefined, null, 'example.com', '127.0.0.2', '::1', '100.63.0.1', '100.128.0.1', '99.88.77.50', '100.88.77', '100.88.77.50.1', 'ts.net', '.ts.net', 'a.ts.net.evil.com', 'a_b.ts.net', 'localhost.evil.com']) assert.equal(address.readerHost(host), false, String(host));
});
