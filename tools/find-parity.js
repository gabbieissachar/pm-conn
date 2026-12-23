'use strict';
// Runs the page's own search (prototype/find.js, with the markdown and tool steps it reads through) over made-up conversations and prints the Swift file that holds
// the answers: node tools/find-parity.js "$(git rev-parse --show-toplevel)" > Tests/ConnReaderTests/FindParityData.swift
const vm = require('vm');
const data = require('./page-data');

const at = (minute) => Date.UTC(2026, 10, 30, 8, minute) / 1000;
const turn = (uid, extra) => ({ uid, source: 'captain', kind: 'message', label: 'You', input: '', reply: '', reply_words: 0, narration: [], narration_words: 0, folded: false, verdict: 'no-action', at: at(0), reply_at: null, ...extra });

const SESSIONS = [
  { id: 'aaaa1111', exchanges: [
    turn('t1', { input: 'Where is the   catalog import failing?', reply: '## Cause\n\nThe **real cause** is in `import_catalog.py`, not the loader. See [the notes](https://example.com/notes).', reply_words: 20, at: at(1), reply_at: at(3) }),
    turn('t2', { source: 'firstmate', label: 'Firstmate', input: 'doorbell: read your inbox', delivered: ['Check the catalog \u201cquoted\u201d rows \u2014 all of them.'], reply: '| Shop | Rows |\n| - | - |\n| North | 12 |\n\nIt\u2019s done. The catalog rows are in.', reply_words: 15, verdict: 'needs-you', ask_state: 'open', at: at(5), reply_at: at(6) }),
    turn('t3', { source: 'firstmate', label: 'Firstmate', input: 'doorbell: read your inbox', repeat: true, at: at(7) }),
    { uid: null, source: 'session', kind: 'cleared', label: 'Session aaaa0000, cleared later', input: '', at: at(8) },
    turn('t4', { source: 'wake', label: 'catalog watcher', input: 'the catalog watcher rang', reply: 'Catalog check: nothing new.', reply_words: 4, folded: true, at: at(9), reply_at: at(9) }),
    turn('t5', { input: 'run the import again', reply: 'Ran it. One step failed.', reply_words: 5, narration: ['Trying the **import** first.', 'Then the catalog check.'], narration_words: 8, at: at(10), reply_at: at(12),
      steps: [{ k: 'ran', s: 'Run the import', c: 'python3 import_catalog.py --dry-run', f: 1, o: 1 }, { k: 'read', s: 'Read the loader', p: 'src/loader.py', o: 2 }] }),
    turn('t6', { source: 'peer', label: 'worker-two', input: `${'A long message about many things. '.repeat(6)}The catalog word sits in the middle. ${'And then it goes on for a while. '.repeat(8)}`, at: at(13) }),
    turn('t7', { input: `${'🚀 '.repeat(40)}The catalog rocket. ${'🚀 '.repeat(80)}`, at: at(14) }),
  ] },
  { id: 'bbbb2222', exchanges: [
    turn('u1', { input: '\u0130stanbul catalog prices', reply: 'The prices are fine.', reply_words: 4, verdict: 'needs-you', ask_state: 'settled', at: at(2), reply_at: at(4) }),
    turn('u2', { input: 'and the catalog again?', reply: 'Catalog, catalog, catalog.', reply_words: 3, at: at(20), reply_at: at(21) }),
  ] },
  // Each turn is one edge of a rule: an unfolded wake-up, four parts at one time, nothing delivered, an ask from a copy with no ask_state, a window with no space to
  // cut at (and a match that runs past its end), a match at the very start and one at the very end.
  { id: 'cccc3333', exchanges: [
    turn('v1', { source: 'wake', label: 'build watcher', input: 'the build watcher rang', reply: 'A zeppelin was seen.', reply_words: 4, at: at(30), reply_at: at(31) }),
    turn('v2', { input: 'zeppelin', reply: 'zeppelin', reply_words: 1, narration: ['zeppelin'], narration_words: 1, steps: [{ k: 'ran', s: 'zeppelin', c: 'true', o: 1 }], at: at(32) }),
    turn('v3', { source: 'firstmate', label: 'Firstmate', input: 'zeppelin with nothing delivered', delivered: [], at: at(33) }),
    turn('v4', { input: 'any word?', reply: 'Which zeppelin?', reply_words: 2, verdict: 'needs-you', at: at(34) }),
    turn('v5', { input: `a a a ${'x'.repeat(80)}zeppelin${'y'.repeat(98)}zeppelin${'y'.repeat(40)} end`, at: at(35) }),
    turn('v6', { input: `zeppelin ${'and more words '.repeat(12)}`, at: at(36) }),
    turn('v7', { input: 'the last word is zeppelin', at: at(37) }),
  ] },
];

const FOLDS = ['Plain TEXT', 'It\u2019s \u201cQuoted\u201d', 'a\u2013b\u2014c\u2212d', 'non\u00a0breaking', '\u0130stanbul', '\u0130STANBUL Prices'];
const QUERIES = ['Catalog', 'catalog import', '"catalog import"', 'real cause', 'import_catalog.py', 'it\'s done', 'say "unclosed quote', 'rows - all', 'north 12', 'example.com', 'doorbell', 'cleared later', 'nothing new', 'loader', '**', 'a', '', '"" ""', 'a b', '🚀', '"real   cause "'];

function load(root) {
  const sandbox = {};
  vm.createContext(sandbox);
  for (const name of ['vendor/markdown-it.min.js', 'markdown.js', 'steps.js']) vm.runInContext(data.read(root, name), sandbox);
  return vm.runInContext(`${data.read(root, 'find.js')}\nfinder;`, sandbox);
}

function build(root) {
  const finder = load(root);
  const hits = (query, who, scope, sessions) => finder.search(sessions, finder.parse(query).terms, who, scope).map(({ conv, key, count }) => ({ conv, key, count }));
  const searches = [];
  for (const query of QUERIES.filter((q) => finder.parse(q).ok)) {
    searches.push({ query, who: 'any', scope: 'here', conv: 'aaaa1111', hits: hits(query, 'any', 'here', [SESSIONS[0]]) });
  }
  for (const who of finder.filters) {
    searches.push({ query: 'catalog', who, scope: 'here', conv: 'aaaa1111', hits: hits('catalog', who, 'here', [SESSIONS[0]]) });
    searches.push({ query: 'catalog', who, scope: 'all', hits: hits('catalog', who, 'all', SESSIONS) });
  }
  // The one step that failed is not the one that says "loader": Tool steps finds the word, Failed does not.
  for (const who of ['tools', 'failed']) searches.push({ query: 'loader', who, scope: 'here', conv: 'aaaa1111', hits: hits('loader', who, 'here', [SESSIONS[0]]) });
  for (const who of ['any', 'needs']) searches.push({ query: 'zeppelin', who, scope: 'all', hits: hits('zeppelin', who, 'all', SESSIONS) });
  // One word, two words in another order than the text, a phrase, and words whose marks overlap or sit inside each other.
  const snippets = (query) => SESSIONS.flatMap((s) => {
    const { terms } = finder.parse(query);
    return finder.fieldsOf(s).filter((f) => terms.every((t) => f.low.includes(t))).map((f) => ({ query, conv: s.id, key: f.key, ...finder.snippet(f, terms) }));
  });
  return data.plain({
    sessions: SESSIONS,
    folds: FOLDS.map((text) => ({ text, folded: finder.fold(text) })),
    queries: QUERIES.map((query) => ({ query, ...finder.parse(query) })),
    filters: finder.filters,
    parts: SESSIONS.map((s) => ({ conv: s.id, parts: finder.fieldsOf(s).map((f) => ({ key: f.key, who: f.who, label: f.label, at: f.at, needs: f.needs, folded: f.folded, text: finder.partText(f.ex, f.part), low: f.low, failedLow: f.failedLow })) })),
    searches,
    snippets: ['catalog', 'import catalog', '"catalog import"', 'catal talog', 'catalog cat', 'loader import', 'zeppelin', 'zep pelin'].flatMap(snippets),
  });
}

const generate = (root) => data.swiftFile('FindParityData', [
  'Expected data for the native reader\'s search (parity slice Q5, part B): what the page\'s own `prototype/find.js` answers for made-up conversations (`sessions`, the',
  'turns as the page holds them). Generated, do not edit: node tools/find-parity.js "$(git rev-parse --show-toplevel)" > Tests/ConnReaderTests/FindParityData.swift',
  'Offsets and lengths are JavaScript\'s (UTF-16 code units). Every word is invented.',
], build(root));

module.exports = { build, generate };
if (require.main === module) process.stdout.write(generate(process.argv[2]));
