'use strict';
// Holds tools/page-tokens.json to the reader page: the committed manifest must be what tools/page-tokens.js reads from template.html now.
// A page that changes a token fails the first test and the person runs `node tools/page-tokens.js --write`, then looks at the native
// reader's tokens (Tests/ConnReaderTests/PageTokensTests.swift compares them to the file). Run: node --test tools/page-tokens.test.js
// It reads the page and the manifest and writes nothing.
const test = require('node:test');
const assert = require('node:assert');
const fs = require('fs');
const path = require('path');
const { build, format, TEMPLATE, MANIFEST } = require('./page-tokens.js');

const root = path.resolve(__dirname, '..');
const page = fs.readFileSync(path.join(root, TEMPLATE), 'utf8');

test('the committed manifest is what the page gives now', () => {
  const kept = fs.readFileSync(path.join(root, MANIFEST), 'utf8');
  assert.strictEqual(kept, format(build(page)), 'tools/page-tokens.json differs from template.html: run `node tools/page-tokens.js --write`, then check the native tokens');
});

test('the manifest names every colour the native reader draws with, in both schemes', () => {
  const m = build(page);
  for (const name of ['ink', 'muted', 'faint', 'line', 'paper', 'wash', 'you', 'you-wash', 'mate', 'mate-wash', 'ask', 'ask-wash', 'ask-line', 'ok', 'ok-wash', 'open', 'code', 'dim']) {
    assert.ok(m.colors[name], 'missing ' + name);
    assert.match(m.colors[name].light, /^#[0-9a-f]{6}$/);
    assert.match(m.colors[name].dark, /^#[0-9a-f]{6}$/);
    assert.notStrictEqual(m.colors[name].light, m.colors[name].dark, name + ' has the same light and dark value');
  }
});

test('the widths and the body type are the ones the plan names', () => {
  const m = build(page);
  assert.deepStrictEqual(m.widths, { col: 704, measure: 560, gutter: 12, text: 680 });
  assert.deepStrictEqual(m.type.body, { size: 16, line: 1.5 });
  assert.strictEqual(m.date.example, 'Mon, Nov 30 00:53', 'the page\'s own fmtWhen, on a fixed instant in UTC and en-US');
});

test('a changed colour in the page changes the manifest', () => {
  const edited = page.replace('--you: #1f5fd1;', '--you: #1f5fd2;');
  assert.notStrictEqual(edited, page, 'the test edit found its target');
  assert.strictEqual(build(edited).colors.you.light, '#1f5fd2');
  assert.notStrictEqual(format(build(edited)), format(build(page)));
});

test('a changed size in the page changes the manifest', () => {
  const edited = page.replace('font: 16px/1.5 var(--sans)', 'font: 17px/1.5 var(--sans)');
  assert.notStrictEqual(edited, page);
  assert.strictEqual(build(edited).type.body.size, 17);
});

test('a rule the native reader follows that the page lost is an error that names it', () => {
  const edited = page.replace('.md pre {', '.md prefix {');
  assert.notStrictEqual(edited, page);
  assert.throws(() => build(edited), /\.md pre/);
  const noDark = page.replace('@media (prefers-color-scheme: dark)', '@media (prefers-color-scheme: other)');
  assert.throws(() => build(noDark), /dark colour scheme/);
});
