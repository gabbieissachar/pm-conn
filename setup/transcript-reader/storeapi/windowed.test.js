'use strict';
// The windowed page's own rules around a context summary's line (page/windowed.js), run on stand-ins. Binds nothing.
// Run: node --test storeapi/windowed.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const PAGE = fs.readFileSync(path.join(__dirname, 'page', 'windowed.js'), 'utf8');
const body = (name) => PAGE.slice(PAGE.indexOf(`function ${name}(`), PAGE.indexOf('\n  }\n', PAGE.indexOf(`function ${name}(`)) + 5);
const line = (idx, at) => ({ idx, at, source: 'session', kind: 'compacted', reply: '', reply_at: null });
const turn = (idx, more) => ({ idx, at: idx, source: 'captain', kind: 'message', reply: '', reply_at: null, ...more });
const wake = (idx, more) => turn(idx, { source: 'wake', kind: 'status', reply_words: 20, ...more });

function page(turns, marks = {}, previous = null) {
  const main = turns.map((t) => t.idx);  // the nodes in the page, in the order they were added
  const sandbox = {
    S: { turns, previous, answerWords: 15, lastIdx: turns[turns.length - 1].idx, marks: { last_idx: turns[turns.length - 1].idx, last_reply: null, last_reply_any: null, ...marks },
      nodes: new Map(turns.map((t) => [t.idx, t.idx])) },
    main: { insertBefore: (node, next) => { main.splice(main.indexOf(node), 1); main.splice(main.indexOf(next), 0, node); } },
  };
  const source = [/const summaryLine = .*;\n/.exec(PAGE)[0], body('newestTurn'), body('folded'), body('raiseLines'), '({ folded, newestTurn, raiseLines })'].join('\n');
  return { ...vm.runInNewContext(source, sandbox), order: main };
}

test('a summary\'s line stands above a turn that wrote past it, and stays below one that did not', () => {
  const moved = page([turn(1), turn(2, { reply: 'Done.', reply_at: 30 }), line(3, 20), line(4, 25)]);
  moved.raiseLines();
  assert.deepEqual(moved.order, [1, 3, 4, 2]);
  const kept = page([turn(1, { reply: 'Done.', reply_at: 10 }), line(2, 20), turn(3)]);
  kept.raiseLines();
  assert.deepEqual(kept.order, [1, 2, 3]);
});

test('the fold rules look past the line', () => {
  const running = page([turn(1, { reply: 'Ok.' }), wake(2), line(3, 9)], { last_reply: 1, last_reply_any: 1 });
  assert.equal(running.folded(1), false, 'a running turn is not folded because a line follows it');
  assert.equal(running.newestTurn(), 2, 'what is missed after a reconnect starts at the running turn');
  const answer = page([turn(1), line(2, 9), wake(3, { reply: 'long' }), turn(4, { reply: 'later' })], { last_reply: 4, last_reply_any: 4 });
  assert.equal(answer.folded(2), false, 'the answer to your message stays open with a line between them');
});
