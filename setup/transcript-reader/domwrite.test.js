'use strict';

// Tests for the page's `dom` helper (prototype/template.html, near `$`): the poll's painters write through it, and it writes only what differs from the element
// now. Run from the repo root:
//   node --test setup/transcript-reader/domwrite.test.js
// The helper is read out of the template by its text and run in a bare sandbox on stand-ins for elements that count every write made to them (a real page's
// MutationObserver counts the same writes: e2e/idle-writes-check.js).

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const page = fs.readFileSync(path.join(__dirname, 'prototype', 'template.html'), 'utf8');
const start = page.indexOf('  const dom = {');
const source = page.slice(start, page.indexOf('\n  };\n', start) + 5);
assert.ok(start > 0 && source.includes('text(el, value)'), 'the helper is in the template');
const dom = vm.runInNewContext(source + '\ndom', { String, Boolean });

class Text { constructor(data) { this.nodeType = 3; this.data = data; this.nextSibling = null; } }
class Node1 { constructor(text) { this.nodeType = 1; this.textContent = text; this.nextSibling = null; } }
const chain = (nodes) => { nodes.forEach((n, i) => { n.nextSibling = nodes[i + 1] || null; }); return nodes; };
class El {
  constructor(nodes = []) { this.nodes = chain(nodes); this.writes = []; this.attrs = {}; this.held = false; this.props = {}; }
  get firstChild() { return this.nodes[0] || null; }
  set textContent(value) { this.writes.push(['text', value]); this.nodes = value === '' ? [] : chain([new Text(value)]); }
  getAttribute(name) { return name in this.attrs ? this.attrs[name] : null; }
  setAttribute(name, value) { this.writes.push(['attr', name, value]); this.attrs[name] = String(value); }
  get hidden() { return this.held; }
  set hidden(value) { this.writes.push(['hidden', value]); this.held = value; }
}
const withText = (words) => new El([new Text(words)]);

test('text: the words the element already holds are not written again', () => {
  const el = withText('Synced 14:03');
  dom.text(el, 'Synced 14:03');
  assert.equal(el.writes.length, 0);
  dom.text(el, 'Synced 14:04');
  assert.deepEqual(el.writes, [['text', 'Synced 14:04']]);
  dom.text(el, 'Synced 14:04');
  assert.equal(el.writes.length, 1, 'and the new words are held now');
});

test('text: the same words in another case, or with a trailing space, are a change', () => {
  const el = withText('idle');
  dom.text(el, 'Idle');
  dom.text(el, 'Idle ');
  assert.equal(el.writes.length, 2);
});

test('text: a cleared element is empty, not different from "no children": empty over empty writes nothing, empty over words clears, words after empty fill', () => {
  const empty = new El();
  dom.text(empty, '');
  assert.equal(empty.writes.length, 0, 'empty over empty');
  const full = withText('a note');
  dom.text(full, '');
  assert.deepEqual(full.writes, [['text', '']], 'words over empty clears');
  assert.equal(full.firstChild, null);
  dom.text(full, '');
  assert.equal(full.writes.length, 1, 'cleared stays cleared');
  dom.text(full, 'a note');
  assert.equal(full.writes.length, 2, 'filled again after a clear');
  assert.equal(full.firstChild.data, 'a note');
});

test('text: a number is written as its text, and a child element that has the same words is replaced by a text node', () => {
  const count = withText('3');
  dom.text(count, 3);
  assert.equal(count.writes.length, 0, '3 is "3"');
  dom.text(count, 4);
  assert.deepEqual(count.writes, [['text', '4']]);
  const nested = new El([new Node1('Send 1')]);
  dom.text(nested, 'Send 1');
  assert.deepEqual(nested.writes, [['text', 'Send 1']], 'an element child is not a text node: the helper puts the words in as the page drew them');
  const two = new El([new Text('Send'), new Text(' 1')]);
  dom.text(two, 'Send 1');
  assert.equal(two.writes.length, 1, 'two text nodes are not one');
});

test('text: it compares with the element now, so a change made anywhere else is put right on the next call', () => {
  const live = withText('live');
  dom.text(live, 'live');
  live.nodes = chain([new Text('offline')]);  // another function wrote the element between two polls
  dom.text(live, 'live');
  assert.deepEqual(live.writes, [['text', 'live']]);
  assert.equal(live.firstChild.data, 'live');
});

test('attr: a value the attribute holds is not written again; a missing attribute and an empty one are different; values are compared as text', () => {
  const el = new El();
  dom.attr(el, 'aria-label', 'Message alpha');
  dom.attr(el, 'aria-label', 'Message alpha');
  assert.equal(el.writes.length, 1);
  dom.attr(el, 'aria-label', 'Message beta');
  assert.equal(el.writes.length, 2);
  dom.attr(el, 'data-empty', '');
  assert.equal(el.writes.length, 3, 'no attribute is not an empty one');
  dom.attr(el, 'data-empty', '');
  assert.equal(el.writes.length, 3);
  dom.attr(el, 'aria-expanded', true);
  dom.attr(el, 'aria-expanded', 'true');
  assert.equal(el.writes.length, 4, 'true and "true" are one value');
  dom.attr(el, 'aria-expanded', false);
  assert.equal(el.attrs['aria-expanded'], 'false');
});

test('hidden: a flag the element holds is not written again, and one toggled elsewhere between two calls is put right', () => {
  const el = new El();
  dom.hidden(el, false);
  assert.equal(el.writes.length, 0, 'not hidden, asked not hidden');
  dom.hidden(el, 0);
  assert.equal(el.writes.length, 0, 'a falsy value is false');
  dom.hidden(el, 'yes');
  assert.deepEqual(el.writes, [['hidden', true]], 'a truthy value is true');
  dom.hidden(el, true);
  assert.equal(el.writes.length, 1);
  el.held = false;  // another function showed it again between two polls
  dom.hidden(el, true);
  assert.equal(el.writes.length, 2);
  assert.equal(el.hidden, true);
});

test('prop: a property the element holds is not written again; one changed elsewhere is written back', () => {
  const box = { disabled: false, placeholder: 'Message alpha', writes: 0 };
  const watched = new Proxy(box, { set(target, key, value) { target.writes += 1; target[key] = value; return true; } });
  dom.prop(watched, 'disabled', false);
  dom.prop(watched, 'placeholder', 'Message alpha');
  assert.equal(box.writes, 0);
  dom.prop(watched, 'placeholder', 'Message beta');
  assert.equal(box.writes, 1);
  box.disabled = true;  // changed without going through the helper
  dom.prop(watched, 'disabled', false);
  assert.equal(box.writes, 2);
  assert.equal(box.disabled, false);
});
