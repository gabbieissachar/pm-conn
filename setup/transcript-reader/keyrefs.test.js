'use strict';

// Tests for how the reader page links the keys a reply names (prototype/keyrefs.js, and the page's side of it in template.html read as text). Run from the repo root:
//   node --test setup/transcript-reader/keyrefs.test.js
// The build (build_prototype.link_key_mentions, test_key_links.py) decides which keys a reply may link and to which reply; the page finds those keys in the reply's prose.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const refs = vm.runInNewContext(fs.readFileSync(path.join(__dirname, 'prototype', 'keyrefs.js'), 'utf8') + '\nkeyRefs', { String, Object, RegExp });
const TEMPLATE = fs.readFileSync(path.join(__dirname, 'prototype', 'template.html'), 'utf8');
const LINKS = { E1: 'uid-e1', E3: 'uid-e3', F2: 'uid-f2' };
const found = (text, links = LINKS) => Array.from(refs.scan(text, links)).map((f) => [text.slice(f.start, f.end), f.message]);

test('every form a reminder uses links the keys it names: E1, E1=a, a range at both ends, a list', () => {
  assert.deepEqual(found('Your answers to E1-E3 (console theme) are still open.'), [['E1', 'uid-e1'], ['E3', 'uid-e3']]);
  assert.deepEqual(found('Answer as E1=a; F2=b.'), [['E1', 'uid-e1'], ['F2', 'uid-f2']]);
  assert.deepEqual(found('Open: E1, E3 and F2.'), [['E1', 'uid-e1'], ['E3', 'uid-e3'], ['F2', 'uid-f2']]);
  assert.deepEqual(found('**E1** is open'), [['E1', 'uid-e1']]);
});

test('a key with no link, a longer word that ends like a key and a word that only looks like one stay text', () => {
  assert.deepEqual(found('E2 and G9 are not asked.'), []);
  assert.deepEqual(found('HR2, v2, E10 and E1x and xE1 are not the key E1.').map((f) => f[0]), ['E1'], 'only the one that is a word of its own');
  assert.deepEqual(found('E123 and E1_ are no keys'), []);
  assert.deepEqual(found(''), []);
  assert.deepEqual(found('E1', null), []);
  assert.deepEqual(found('E1', { constructor: 'x', toString: 'y' }), [], 'a key is never read off the prototype');
});

test('a link names the reply that asked the key and nothing else, so a key the map holds as anything but a text is no link', () => {
  assert.deepEqual(found('E1', { E1: '' }), []);
  assert.deepEqual(found('E1', { E1: 5 }), []);
  assert.deepEqual(found('E1 E1', { E1: 'u' }), [['E1', 'u'], ['E1', 'u']]);
});

// ---------------------------------------------------------------- the page's side (template.html, read as text)

const between = (from, to) => { const a = TEMPLATE.indexOf(from); assert.ok(a >= 0, from); const b = TEMPLATE.indexOf(to, a); assert.ok(b > a, to); return TEMPLATE.slice(a, b); };

test('the page links the keys of a reply from the reply\'s own key_links, in its prose only, after the paths and the sessions', () => {
  assert.match(TEMPLATE, /^\/\*__KEYREFS__\*\/$/m, 'keyrefs.js is pasted into the page');
  const link = between('function linkKeyRefs(box, ex, sid) {', 'function linkSessionRefs(box, sid) {');
  assert.match(link, /if \(!sid \|\| !ex \|\| !ex\.key_links\) return box;/, 'nothing to link with no conversation or with no links');
  assert.match(link, /host\.closest\("a, pre, code, button"\)/, 'a link, a code block or span and a button keep their words');
  assert.match(link, /keyRefs\.scan\(text, links\)/);
  assert.match(link, /a\.href = "#s=" \+ sid \+ "&m=" \+ f\.message;/, 'the address of a message link (the whole session id: two conversations can share the first 8 characters), which the page follows in place');
  assert.match(link, /\$\("a", "key-ref", /);
  const draw = between('linkFilePaths(md, sid);', 'if (sid && ex.uid) md.dataset.find');
  assert.ok(draw.indexOf('linkSessionRefs(md, sid);') >= 0 && draw.indexOf('linkKeyRefs(md, ex, sid);') > draw.indexOf('linkSessionRefs(md, sid);'), 'paths, then sessions, then keys');
});

test('a key link has a style of its own, shown as a link in a reply', () => {
  assert.match(TEMPLATE, /\.md a\.key-ref \{[^}]*text-decoration: underline dotted/);
  assert.match(TEMPLATE, /\.md a\.key-ref:focus-visible \{/);
});

test('Back from a key link puts the place the link was clicked at back, which no hashchange does (the page rewrote the entry\'s address to the conversation\'s own)', () => {
  const click = between('function linkKeyRefs(box, ex, sid) {', 'function linkSessionRefs(box, sid) {');
  assert.match(click, /history\.replaceState\(\{ \.\.\.\(history\.state \|\| \{\}\), refBack: \{ session: sid, y: Math\.round\(window\.scrollY\) \} \}, "", location\.href\)/, 'the place is kept in the entry being left, as a session link keeps it');
  const back = between('window.addEventListener("popstate", () => {', '  });');
  assert.match(back, /back\.session === here\.id/, 'only for the conversation on screen');
  assert.match(back, /window\.scrollTo\(0, back\.y\)/);
});
