'use strict';

// The turn id a reply card carries (README.md, "A reply card names its turn"): a host that shows the page reads it. Run from the repo root:
//   node --test setup/transcript-reader/replyturn.test.js
// The rule is read from template.html. The cards drawn in a real browser are e2e/reply-turn-check.js.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');

const PAGE = fs.readFileSync(path.join(__dirname, 'prototype', 'template.html'), 'utf8');

test('every reply card carries its turn id as data-turn, before anything about pins, and the pin key stays data-msg', () => {
  const card = PAGE.slice(PAGE.indexOf('function replyCard('), PAGE.indexOf('const fix = sheetFixOffered('));
  const turn = card.indexOf('if (ex.uid) card.dataset.turn = ex.uid;');
  assert.ok(turn > 0, 'the card gets data-turn from the turn\'s id');
  assert.ok(turn < card.indexOf('if (sid && ex.reply)'), 'it is set for every card, not only where a pin is drawn');
  assert.ok(card.includes('card.dataset.msg = pinKey(ex, "reply");'), 'data-msg is the pin key');
  const input = PAGE.indexOf('function inputBlock(');
  assert.equal(/dataset\.turn/.test(PAGE.slice(input, input + 3000)), false, 'a message of yours carries no data-turn');
});

test('the README names what a host reads', () => {
  const readme = fs.readFileSync(path.join(__dirname, 'README.md'), 'utf8');
  const section = readme.slice(readme.indexOf('## A reply card names its turn'), readme.indexOf('## Markdown files open in an editor'));
  for (const word of ['`data-turn`', '`.reply[data-turn]`', '`data-msg` is unchanged', 'full reader page and the lite page']) assert.ok(section.includes(word), word);
});
